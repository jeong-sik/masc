(** Core execution body for keeper tool AGENT_CORE handler. *)

open Keeper_tools_agent_core_handler_telemetry

type execution_result =
  { tool_result : Tool_result.result
  ; returned : string
  ; failure_effect_disposition : Tool_result.failure_effect_disposition option
  ; deferred_kind : Keeper_tool_execution.deferred_kind option
  ; terminal_effect_receipt : Keeper_tool_execution.terminal_effect_receipt option
  }

let producer_payload ~raw = function
  | Some data -> data
  | None -> `String raw
;;

let project ~name ~start_time (result : Keeper_tool_execution.t) =
  let raw = result.raw_output in
  let data = producer_payload ~raw result.data in
  let output () : Tool_result.output_payload =
    { retained_artifacts = result.retained_artifacts
    ; tool_name = name
    ; content_blocks = result.content_blocks
    ; data
    ; metadata = result.metadata
    ; duration_ms = Tool_timing.elapsed_ms start_time
    }
  in
  let tool_result, failure_effect_disposition =
    match result.disposition with
    | Tool_result.Completed () -> Tool_result.Completed (output ()), None
    | Tool_result.Deferred () ->
      Tool_result.Deferred (output ()), Some result.failure_effect_disposition
    | Tool_result.Failed class_ ->
      let failure =
        Tool_result.make_err ~tool_name:name ~class_ ~start_time
          ~effect_disposition:result.failure_effect_disposition
          ~data ?metadata:result.metadata raw
      in
      failure, Some result.failure_effect_disposition
  in
  { tool_result
  ; returned = Option.value result.whole_text ~default:raw
  ; failure_effect_disposition
  ; deferred_kind = result.deferred_kind
  ; terminal_effect_receipt = result.terminal_effect_receipt
  }
;;

(* The hook that writes the row sees only Agent Core's result, so the rest of
   what the producer said goes to it with the invocation. *)
let carry_to_row ~tool_name (result : Keeper_tool_execution.t) invocation =
  let board_action =
    Option.map
      (Board_tool_evidence.for_tool ~tool_name)
      (Board_tool_evidence.of_metadata result.metadata)
  in
  let file_snapshots =
    match result.file_change_evidence, result.data with
    | Some _, Some data -> Tool_output.normalized_artifact_refs_in_json data
    | Some _, None | None, _ -> []
  in
  let execution_evidence = Keeper_tool_outcome_metadata.execution_evidence_of_metadata result.metadata in
  Keeper_tool_invocation.carry invocation (fun carried ->
    { carried with
      disposition = Some result.disposition
    ; board_action
    ; execution_evidence
    ; file_change = result.file_change_evidence
    ; file_snapshots
    ; file_target = result.file_target
    ; artifacts = carried.artifacts @ result.retained_artifacts
    ; made_attachments = result.made_attachments
    })
;;

let execute_with_observers
      ~capability_surface
      ~(name : string)
      ?descriptor
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(publication_recovery :
          Keeper_publication_recovery_availability.turn_context)
      ~(ctx_snapshot : Keeper_types.working_context)
      ~(keeper_turn_id : int option)
      ?source_context
      ?prepared_file
      ?turn_sandbox_factory
      ?sw
      ?clock
      ?proc_mgr
      ?net
      ?mcp_session_id
      ?continuation_channel
      ~principal
      ~release_post
      ?gate_context
      ?gate_grant
      ?execution_scope
      ?agent_core_invocation
      ?result_projection
      ~(input : Yojson.Safe.t)
      ()
  : execution_result
  =
  (* #35456: the parent invocation's identity rides into the dispatch context
     so in-process sub-calls (vision candidate attempts) can join their
     start/termination rows to this call. *)
  let parent_tool_use_id =
    Option.map Agent_core.Tool_contract.Invocation.tool_use_id agent_core_invocation
  in
  (* The outer Keeper turn this call belongs to, the same number the tool-call
     ledger files it under; tools that record per-turn evidence name their
     turn with it. *)
  let turn_ref =
    Option.map
      (fun absolute_turn ->
         Ids.Turn_ref.make
           ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
           ~absolute_turn)
      keeper_turn_id
  in
  let dispatch () =
    match descriptor with
    | None ->
      Keeper_tool_dispatch_runtime.execute_keeper_tool_call_for_capability_surface_with_outcome
        ~capability_surface
        ~config
        ~meta
        ~publication_recovery
        ~ctx_work:ctx_snapshot
        ?source_context
        ?prepared_file
        ?turn_sandbox_factory
        ?sw
        ?clock
        ?proc_mgr
        ?net
        ?mcp_session_id
        ?continuation_channel
        ~principal
        ~release_post
        ?gate_context
        ?turn_ref
        ?gate_grant
        ?tool_use_id:parent_tool_use_id
        ?result_projection
        ?execution_scope
        ~name
        ~input
        ()
    | Some descriptor ->
      Keeper_tool_dispatch_runtime.execute_keeper_tool_descriptor_for_capability_surface_with_outcome
        ~capability_surface
        ~config
        ~meta
        ~publication_recovery
        ~ctx_work:ctx_snapshot
        ?source_context
        ?prepared_file
        ?turn_sandbox_factory
        ?sw
        ?clock
        ?proc_mgr
        ?net
        ?mcp_session_id
        ?continuation_channel
        ~principal
        ~release_post
        ?gate_context
        ?turn_ref
        ?gate_grant
        ?tool_use_id:parent_tool_use_id
        ?result_projection
        ?execution_scope
        ~descriptor
        ~input
        ()
  in
  let start_time = Tool_timing.start () in
  let origin, result =
    match dispatch () with
    | result -> Execution, result
    | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn) ->
      raise exn
    | exception exn ->
      let message = failure_detail (Printexc.to_string exn) in
      Raised, Keeper_tool_execution.failure_data ~class_:Tool_result.Runtime_failure
        ~message `Null
  in
  (* Finalize before the first observer. A later reporting problem must
     never become a second failure result for an effect that succeeded. *)
  let execution = project ~name ~start_time result in
  Option.iter (carry_to_row ~tool_name:name result) agent_core_invocation;
  publish ~origin ~config ~keeper_name:meta.name ~keeper_turn_id
    ~output:result.raw_output ~agent_core_invocation
    ?already_observed_by:result.already_observed_by execution.tool_result;
  execution
;;
