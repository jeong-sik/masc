(** Keeper_tools_agent_core_handler — Tool handler factory for Agent.run().

    Skeleton module: validation and dispatch. The heavy execution body lives
    in [Keeper_tools_agent_core_handler_exec]; telemetry helpers live in
    [Keeper_tools_agent_core_handler_telemetry].

    @since P1 extraction *)

open Keeper_tools_agent_core_handler_telemetry

let make_keeper_tool_handler
      ~capability_surface
      ~(name : string)
      ?descriptor
      ?model_name
      ~(input_schema : Yojson.Safe.t)
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(publication_recovery :
          Keeper_publication_recovery_availability.turn_context)
      ~(ctx_snapshot : Keeper_types.working_context)
      ~(keeper_turn_id : unit -> int option)
      ?source_context
      ?prepared_file
      ?turn_sandbox_factory
      ?clock
      ?continuation_channel
      ~principal
      ~release_post
      ?gate_context
      ?gate_grant
      ?execution_scope
      ?record_gate_result
      ?observe_execution_evidence
      ?on_completed
      ?on_deferred
      ?on_external_effect_deferred
      ?on_failed
      ?prepare_input
      ()
  : ?agent_core_invocation:Agent_core.Tool_contract.Invocation.t
    -> ?result_projection:Tool_output.model_projection
    -> Yojson.Safe.t
    -> Tool_result.result
  =
  let has_handler expected =
    match descriptor with
    | Some d -> d.Keeper_tool_descriptor.runtime_handler = expected
    | None -> false
  in
  if
    Option.is_some prepared_file
    && not
         (has_handler Keeper_tool_descriptor.Tool_edit_file
          || has_handler Keeper_tool_descriptor.Tool_write_file)
  then invalid_arg "a prepared file requires the canonical Edit or Write descriptor";
  let input_schema =
    match descriptor with
    | None -> input_schema
    | Some supplied ->
      (match
         Keeper_capability_surface.find_descriptor_by_id
           capability_surface
           supplied.Keeper_tool_descriptor.id
       with
       | Some canonical
         when canonical == supplied
              && String.equal name canonical.Keeper_tool_descriptor.internal_name ->
         canonical.input_schema
       | Some _ | None ->
         invalid_arg
           "make_keeper_tool_handler: exact descriptor dispatch requires process-owned canonical authority")
  in
  let prepare_input =
    match descriptor, model_name, prepare_input with
    | Some canonical, Some model_name, _ ->
      fun input ->
        Keeper_tool_descriptor_resolution.prepare_model_input_for_descriptor
          ~tool_name:model_name
          canonical
          ~input
    | Some _, None, _ ->
      invalid_arg
        "make_keeper_tool_handler: exact descriptor dispatch requires its model-visible name"
    | None, Some _, _ ->
      invalid_arg
        "make_keeper_tool_handler: model-visible name requires exact descriptor authority"
    | None, None, Some prepare -> prepare
    | None, None, None ->
      fun input ->
        Tool_input_validation.validate_args
          ~schema:input_schema
          ~name
          ~args:input
          ()
  in
  let record_result ~input ~returned result =
    Option.iter
      (fun record ->
         record
           (Keeper_gate_causal_context.completed_call ~operation:name ~input ~returned result))
      record_gate_result;
    result
  in
  let observe_terminal_execution_result
        ~failure_effect_disposition
        ~deferred_kind
        (execution : Keeper_tools_agent_core_handler_exec.execution_result)
        (result : Tool_result.result)
    =
    (match result with
     | Tool_result.Completed _ ->
       Option.iter
         (fun completed -> completed execution.terminal_effect_receipt)
         on_completed
     | Tool_result.Deferred _ ->
       (match deferred_kind with
        | Some (Keeper_tool_execution.External_effect_deferred {approval_id}) ->
          Option.iter
            (fun deferred -> deferred ~approval_id)
            on_external_effect_deferred
        | None | Some Keeper_tool_execution.Generic_deferred ->
          Option.iter (fun deferred -> deferred ()) on_deferred)
     | Tool_result.Failed { class_; message; _ } ->
       let effect_disposition =
         Option.value
           ~default:Tool_result.Effect_outcome_unknown
           failure_effect_disposition
       in
       (match effect_disposition with
        | Tool_result.Proven_pre_effect -> ()
        | Tool_result.Proven_post_effect | Tool_result.Effect_outcome_unknown ->
          Option.iter
            (fun failed ->
               failed
                 { Keeper_tools_agent_core.failure_class = class_
                 ; effect_disposition
                 ; detail =
                     Keeper_terminal_effect_detail.Tool_failed
                       { internal_tool_name = name; message }
                 })
            on_failed)
    );
    result
  in
  fun ?agent_core_invocation ?result_projection raw_input ->
    let call_source_context = Option.bind source_context (fun snapshot -> snapshot ()) in
    let call_keeper_turn_id =
      match call_source_context with
      | Some context -> context.Keeper_tool_call_log_context.keeper_turn_id
      | None -> keeper_turn_id ()
    in
    let handle_validation_error ~input (validation_result : Tool_result.result) =
      (* The handler owns the internal name, including the I/O visibility
         policy it selects. A preparer may only have seen a public alias. *)
      let validation_result : Tool_result.result =
        match validation_result with
        | Tool_result.Failed failure ->
          let metadata =
            match failure.metadata with
            | Some _ as metadata -> metadata
            | None -> Some (Tool_result.data validation_result)
          in
          Tool_result.Failed { failure with tool_name = name; metadata }
        | Tool_result.Completed payload | Tool_result.Deferred payload ->
          (* A preparation error cannot certify a completion or receipt. *)
          Tool_result.Failed
            { effect_disposition = Proven_pre_effect
            ; class_ = Runtime_failure
            ; message = "Input preparation returned an inconsistent rejection"
            ; data_source = Message_as_data
            ; tool_name = name
            ; metadata = None
            ; duration_ms = payload.duration_ms
            }
      in
      Option.iter
        (fun invocation ->
          let rejected = Keeper_tool_execution.of_tool_result validation_result in
          Keeper_tool_invocation.carry invocation (fun carried ->
            { carried with disposition = Some rejected.disposition }))
        agent_core_invocation;
      Option.iter
        (fun observe ->
           observe
             ~failure_effect_disposition:(Some Tool_result.Proven_pre_effect)
             ~deferred_kind:None)
        observe_execution_evidence;
      publish ~origin:Validation ~config ~keeper_name:meta.name ~keeper_turn_id:call_keeper_turn_id
        ~output:(Tool_result.message validation_result) ~agent_core_invocation
        validation_result;
      (* Input rejection is proven pre-effect. Keep it in dispatch telemetry,
         but do not poison the request-scoped terminal-effect state. *)
      validation_result
      |> record_result ~input ~returned:(Tool_result.message validation_result)
    in
    (* The observers that record this call read the Keeper and outbound turn
       lineage from here. Never borrow an enclosing caller's turn lineage
       across a different Keeper boundary. *)
    let same_keeper =
      match Dispatch_caller.current_keeper () with
      | Some current -> String.equal current meta.name
      | None -> false
    in
    let call_turn_ref =
      match Option.bind call_source_context Keeper_tool_call_log_context.source_turn_ref with
      | Some _ as ref_opt -> ref_opt
      | None -> if same_keeper then Dispatch_caller.current_turn_ref () else None
    in
    let call_causal_origin =
      if same_keeper then Dispatch_caller.current_causal_origin () else None
    in
    Dispatch_caller.with_keeper_turn
      ~keeper:meta.name
      ?turn_ref:call_turn_ref
      ?causal_origin:call_causal_origin
    @@ fun () ->
    match prepare_input raw_input with
    | Error validation_result ->
      handle_validation_error ~input:raw_input validation_result
    | Ok input ->
          let current_clock =
            match clock with
            | Some clock -> Some clock
            | None -> Eio_context.get_clock_opt ()
          in
          let run_with_current_eio_context ?clock () =
            let sw = Eio_context.get_switch_opt () in
            let net = Eio_context.get_net_opt () in
            let proc_mgr =
              match Process_eio.get_proc_mgr () with
              | Ok proc_mgr -> Some proc_mgr
              | Error _ -> None
            in
            let execution =
              Keeper_tools_agent_core_handler_exec.execute_with_observers
                ~capability_surface
                ~name
                ?descriptor
                ~config
                ~meta
                ~publication_recovery
                ~ctx_snapshot
                ~keeper_turn_id:call_keeper_turn_id
                ?source_context:call_source_context
                ?prepared_file
                ?turn_sandbox_factory
                ?sw
                ?clock
                ?proc_mgr
                ?net
                ?continuation_channel
                ~principal
                ~release_post
                ?gate_context
                ?gate_grant
                ?execution_scope
                ?agent_core_invocation
                ?result_projection
                ~input
                ()
            in
            Option.iter
              (fun observe ->
                 observe
                   ~failure_effect_disposition:
                     execution.failure_effect_disposition
                   ~deferred_kind:execution.deferred_kind)
              observe_execution_evidence;
            execution.tool_result
            |> record_result ~input ~returned:execution.returned
            |> observe_terminal_execution_result
                 ~failure_effect_disposition:
                   execution.failure_effect_disposition
                 ~deferred_kind:execution.deferred_kind
                 execution
          in
          (* Named per call so a run on the main domain inside a tool reads
             as [tool <name>] in the trace. *)
          Eio_guard.with_named_switch ("tool " ^ name) (fun () ->
            run_with_current_eio_context ?clock:current_clock ())
;;
