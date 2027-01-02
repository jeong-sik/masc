(** Tool bundle assembly for keeper AGENT_CORE execution.

    [make_tool_bundle] builds the full [tool_bundle] from each descriptor's
    single explicit Keeper-model projection, and [make_tools] is the
    convenience wrapper returning only [.tools].

    Extracted from [Keeper_tools_agent_core_handler] to keep that module
    focused on per-tool handler construction. *)

open Keeper_tools_agent_core
open Result.Syntax

type runtime_media_gate =
  | Always_admitted
  | Requires_vision_input
  | Fallback_vision_only
  | Requires_image_generator
  | Requires_attached_service

let runtime_media_gate_of_descriptor (descriptor : Keeper_tool_descriptor.t) =
  match descriptor.runtime_handler with
  | Keeper_tool_descriptor.Tool_read_image -> Requires_vision_input
  | Keeper_tool_descriptor.Tool_analyze_image -> Fallback_vision_only
  | Keeper_tool_descriptor.Tool_generate_image -> Requires_image_generator
  (* Only a Keeper whose turn offers a tool of an attached service is offered
     the tool that reads that service's documents. *)
  | Keeper_tool_descriptor.Tool_identity_resource -> Requires_attached_service
  | Keeper_tool_descriptor.Tool_lane_addon _
  | Keeper_tool_descriptor.Tool_machine _
  | Keeper_tool_descriptor.Tool_execute
  | Keeper_tool_descriptor.Tool_search_files
  | Keeper_tool_descriptor.Tool_read_file
  | Keeper_tool_descriptor.Tool_edit_file
  | Keeper_tool_descriptor.Tool_write_file
  | Keeper_tool_descriptor.Tool_lane_status
  | Keeper_tool_descriptor.Tool_tools_list
  | Keeper_tool_descriptor.Tool_capability_search
  | Keeper_tool_descriptor.Tool_context_status
  | Keeper_tool_descriptor.Tool_peer_artifact
  | Keeper_tool_descriptor.Tool_artifact_read
  | Keeper_tool_descriptor.Tool_skill_validate
  | Keeper_tool_descriptor.Tool_identity_link
  | Keeper_tool_descriptor.Tool_identity_rest
  | Keeper_tool_descriptor.Tool_artifact_draft
  | Keeper_tool_descriptor.Tool_artifact_publish
  | Keeper_tool_descriptor.Tool_skill_publish
  | Keeper_tool_descriptor.Tool_skill_update
  | Keeper_tool_descriptor.Tool_workspace_memory_read
  | Keeper_tool_descriptor.Tool_memory_search
  | Keeper_tool_descriptor.Tool_memory_retract
  | Keeper_tool_descriptor.Tool_memory_write
  | Keeper_tool_descriptor.Tool_constitution_write
  | Keeper_tool_descriptor.Tool_constitution_read
  | Keeper_tool_descriptor.Tool_constitution_remove
  | Keeper_tool_descriptor.Tool_wiki_search
  | Keeper_tool_descriptor.Tool_wiki_read
  | Keeper_tool_descriptor.Tool_surface_read
  | Keeper_tool_descriptor.Tool_surface_post
  | Keeper_tool_descriptor.Tool_surface_react
  | Keeper_tool_descriptor.Tool_surface_start_thread
  | Keeper_tool_descriptor.Tool_surface_slack_session
  | Keeper_tool_descriptor.Tool_ide_annotate
  | Keeper_tool_descriptor.Tool_voice_dispatch
  | Keeper_tool_descriptor.Tool_task_dispatch
  | Keeper_tool_descriptor.Tool_board_dispatch
  | Keeper_tool_descriptor.Tool_masc_task_dispatch
  | Keeper_tool_descriptor.Tool_masc_plan_dispatch
  | Keeper_tool_descriptor.Tool_masc_run_dispatch
  | Keeper_tool_descriptor.Tool_masc_agent_dispatch
  | Keeper_tool_descriptor.Tool_masc_workspace_dispatch
  | Keeper_tool_descriptor.Tool_masc_misc_dispatch
  | Keeper_tool_descriptor.Tool_web_search
  | Keeper_tool_descriptor.Tool_web_fetch
  | Keeper_tool_descriptor.Tool_browser_tabs
  | Keeper_tool_descriptor.Tool_browser_read
  | Keeper_tool_descriptor.Tool_browser_goto
  | Keeper_tool_descriptor.Tool_browser_act
  | Keeper_tool_descriptor.Tool_browser_interact
  | Keeper_tool_descriptor.Tool_masc_agent_timeline_dispatch
  | Keeper_tool_descriptor.Tool_masc_schedule_dispatch
  | Keeper_tool_descriptor.Tool_keeper_fork_dispatch
  | Keeper_tool_descriptor.Tool_keeper_check_dispatch
  | Keeper_tool_descriptor.Tool_receipt_wait
  | Keeper_tool_descriptor.Tool_keeper_code_query_dispatch
  | Keeper_tool_descriptor.Tool_masc_keeper_dispatch
  | Keeper_tool_descriptor.Tool_masc_file_dispatch
  | Keeper_tool_descriptor.Tool_masc_wiki_dispatch
  | Keeper_tool_descriptor.Tool_music_render -> Always_admitted

let terminal_externalization_failure
      state
      ({ kind; message } : Tool_bridge.externalization_error)
  =
  match state with
  | Keeper_tools_agent_core.Terminal_effect_completed _ ->
    let detail =
      match kind with
      | Tool_bridge.Artifact_storage_failure ->
        Keeper_terminal_effect_detail.Output_artifact_unstored { message }
      | Tool_bridge.Inline_budget_exceeded ->
        Keeper_terminal_effect_detail.Output_over_inline_budget { message }
    in
    Some
      { Keeper_tools_agent_core.failure_class = Tool_result.Runtime_failure
      ; effect_disposition = Tool_result.Proven_post_effect
      ; detail
      }
  | ( Keeper_tools_agent_core.Terminal_effect_open
    | Keeper_tools_agent_core.Deferred_tool_result
    | Keeper_tools_agent_core.External_effect_deferred
    | Keeper_tools_agent_core.Terminal_effect_failed _ ) ->
    None
;;

let initial_terminal_effect_state inputs =
  match List.filter_map Keeper_gate_replay.input_replay_execution inputs with
  | [ { Keeper_gate_replay.outcome =
          ( Keeper_gate_replay.Applied _
          | Keeper_gate_replay.Applied_with_warning _ )
      ; terminal_effect_receipt = Some receipt
      } ] ->
    Keeper_tools_agent_core.Terminal_effect_completed receipt
  | []
  | _ :: _ :: _
  | [ { Keeper_gate_replay.outcome =
          ( Keeper_gate_replay.Applied _
          | Keeper_gate_replay.Applied_with_warning _ )
      ; terminal_effect_receipt = None
      } ]
  | [ { Keeper_gate_replay.outcome =
          ( Keeper_gate_replay.Not_applicable
          | Keeper_gate_replay.Failed _
          | Keeper_gate_replay.Indeterminate _
          | Keeper_gate_replay.Repair_required _
          | Keeper_gate_replay.Resolution_absent _ )
      ; _
      } ] -> Keeper_tools_agent_core.Terminal_effect_open
;;

(* The failure callback every ordinary descriptor's handler receives. The
   handler calls it only for a post-effect or unknown failure; whether that
   ends the turn is Keeper_tool_failure_boundary's decision. *)
let ordinary_on_failed
      ~mark_terminal_effect_failed
      handler
      (failure : Keeper_tools_agent_core.terminal_effect_failure)
  =
  if Keeper_tool_failure_boundary.ends_turn handler failure.effect_disposition
  then mark_terminal_effect_failed failure
;;

(* The wait tool is an ordinary call: Agent Core does not end the run after
   it. Its completion carries the request the turn ends on, and the cooperative
   boundary reads that from the terminal state
   (Keeper_tool_terminal_boundary). A completed wait without its receipt is a
   producer bug and fails the turn rather than ending it with no wait. *)
let receipt_wait_on_completed
      ~mark_terminal_effect_completed
      ~mark_terminal_effect_failed
      (descriptor : Keeper_tool_descriptor.t)
  =
  match descriptor.runtime_handler with
  | Keeper_tool_descriptor.Tool_receipt_wait ->
    Some
      (function
        | Some (Keeper_tool_execution.Receipt_wait_requested _ as receipt) ->
          mark_terminal_effect_completed receipt
        | Some (Keeper_tool_execution.Surface_post_completed _) | None ->
          mark_terminal_effect_failed
            { Keeper_tools_agent_core.failure_class = Tool_result.Runtime_failure
            ; effect_disposition = Tool_result.Effect_outcome_unknown
            ; detail =
                Keeper_terminal_effect_detail.Terminal_tool_receipt_missing
                  { internal_tool_name = descriptor.internal_name }
            })
  | Keeper_tool_descriptor.Tool_lane_addon _
  | Keeper_tool_descriptor.Tool_machine _
  | Keeper_tool_descriptor.Tool_execute
  | Keeper_tool_descriptor.Tool_search_files
  | Keeper_tool_descriptor.Tool_read_file
  | Keeper_tool_descriptor.Tool_edit_file
  | Keeper_tool_descriptor.Tool_write_file
  | Keeper_tool_descriptor.Tool_lane_status
  | Keeper_tool_descriptor.Tool_tools_list
  | Keeper_tool_descriptor.Tool_capability_search
  | Keeper_tool_descriptor.Tool_context_status
  | Keeper_tool_descriptor.Tool_peer_artifact
  | Keeper_tool_descriptor.Tool_artifact_read
  | Keeper_tool_descriptor.Tool_skill_validate
  | Keeper_tool_descriptor.Tool_identity_link
  | Keeper_tool_descriptor.Tool_identity_resource
  | Keeper_tool_descriptor.Tool_identity_rest
  | Keeper_tool_descriptor.Tool_artifact_draft
  | Keeper_tool_descriptor.Tool_artifact_publish
  | Keeper_tool_descriptor.Tool_skill_publish
  | Keeper_tool_descriptor.Tool_skill_update
  | Keeper_tool_descriptor.Tool_workspace_memory_read
  | Keeper_tool_descriptor.Tool_memory_search
  | Keeper_tool_descriptor.Tool_memory_retract
  | Keeper_tool_descriptor.Tool_memory_write
  | Keeper_tool_descriptor.Tool_constitution_write
  | Keeper_tool_descriptor.Tool_constitution_read
  | Keeper_tool_descriptor.Tool_constitution_remove
  | Keeper_tool_descriptor.Tool_wiki_search
  | Keeper_tool_descriptor.Tool_wiki_read
  | Keeper_tool_descriptor.Tool_surface_read
  | Keeper_tool_descriptor.Tool_surface_post
  | Keeper_tool_descriptor.Tool_surface_react
  | Keeper_tool_descriptor.Tool_surface_start_thread
  | Keeper_tool_descriptor.Tool_surface_slack_session
  | Keeper_tool_descriptor.Tool_ide_annotate
  | Keeper_tool_descriptor.Tool_voice_dispatch
  | Keeper_tool_descriptor.Tool_task_dispatch
  | Keeper_tool_descriptor.Tool_board_dispatch
  | Keeper_tool_descriptor.Tool_masc_task_dispatch
  | Keeper_tool_descriptor.Tool_masc_plan_dispatch
  | Keeper_tool_descriptor.Tool_masc_run_dispatch
  | Keeper_tool_descriptor.Tool_masc_agent_dispatch
  | Keeper_tool_descriptor.Tool_masc_workspace_dispatch
  | Keeper_tool_descriptor.Tool_masc_misc_dispatch
  | Keeper_tool_descriptor.Tool_web_search
  | Keeper_tool_descriptor.Tool_web_fetch
  | Keeper_tool_descriptor.Tool_browser_tabs
  | Keeper_tool_descriptor.Tool_browser_read
  | Keeper_tool_descriptor.Tool_browser_goto
  | Keeper_tool_descriptor.Tool_browser_act
  | Keeper_tool_descriptor.Tool_browser_interact
  | Keeper_tool_descriptor.Tool_masc_agent_timeline_dispatch
  | Keeper_tool_descriptor.Tool_masc_schedule_dispatch
  | Keeper_tool_descriptor.Tool_keeper_fork_dispatch
  | Keeper_tool_descriptor.Tool_keeper_check_dispatch
  | Keeper_tool_descriptor.Tool_keeper_code_query_dispatch
  | Keeper_tool_descriptor.Tool_masc_keeper_dispatch
  | Keeper_tool_descriptor.Tool_masc_file_dispatch
  | Keeper_tool_descriptor.Tool_masc_wiki_dispatch
  | Keeper_tool_descriptor.Tool_analyze_image
  | Keeper_tool_descriptor.Tool_read_image
  | Keeper_tool_descriptor.Tool_generate_image
  | Keeper_tool_descriptor.Tool_music_render -> None
;;

(* The snapshot holds the conversation of the turn and the input of each call
   it already made. It leaves this host masked, as the copy an approval judge
   reads is ({!Keeper_gate_cable}), and without the Keeper's own reasoning. *)
let turn_sent_outside ~(config : Workspace.config) ~keeper_name snapshot =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let secrets =
      Keeper_secret_redaction.snapshot ~base_path:config.base_path ~keeper_name
    in
    let turn, (_ : int) = Hitl_summary_request.drop_thinking_blocks snapshot in
    Keeper_tool_approval_policy.redact_input
      ~redact_text:(Keeper_secret_redaction.redact_approval_text secrets)
      turn)
;;

let make_tool_bundle_for_capability_surface
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(publication_recovery :
          Keeper_publication_recovery_availability.turn_context)
      ~(ctx_snapshot : Keeper_types.working_context)
      ?clock
      ?continuation_channel
      ~principal
      ~release_post
      ?gate_context
      ?(hitl_resolutions = Keeper_hitl_resolution_batch.empty)
      ?on_gate_deferred
      ?(identity_surface : Keeper_tools_agent_core.attached_surface option)
      ?(attached_tool_loading = Keeper_types_profile_defaults.Attached_deferred)
      ?turn_ctx_cell
      ?(checkpoint_owner = fun () -> None)
      ?(tool_result_inline_ceiling_bytes = fun () -> Common.max_tool_result_wire_bytes)
      ?execution_scope
      ?(accepted_receipt_waits = [])
      ~turn_sandbox_factory
      ~capability_surface
      ()
  : (tool_bundle, Tool_bridge.schema_error) result
  =
  (* Which lane will execute this call. The bundle is built before the turn
     resolves a runtime, so this is asked per call rather than read now.

     [Store_above] is constructed in exactly one place —
     [Tool_output.default_model_projection] — so matching it here is matching
     "the tool did not choose a projection". A descriptor that did choose one
     ([keeper.artifact.read] is the only one today) keeps it: its page size
     answers a different question than the wire ceiling. An attached tool has
     no descriptor and takes the default. *)
  let model_projection_for_call (declared : Tool_output.model_projection) () =
    match checkpoint_owner (), declared with
    | Some Runtime_execution.Masc_agent_core, Tool_output.Store_above _ ->
      Tool_output.agent_core_model_projection
    | Some Runtime_execution.Official_client, Tool_output.Store_above _ ->
      Tool_output.Store_above
        { threshold_bytes = tool_result_inline_ceiling_bytes () }
    | (Some Runtime_execution.Official_client | None), projection
    | Some Runtime_execution.Masc_agent_core, (Tool_output.Inline_up_to _ as projection) ->
      projection
  in
  (* The per-run carrier is filled after bundle construction. Each handler
     freezes this context at invocation entry before input preparation. *)
  let source_context () =
    Option.map
      (fun cell -> Keeper_tool_call_log_context.get_turn_context_record ~cell ())
      turn_ctx_cell
  in
  let keeper_turn_id () =
    Option.bind (source_context ()) (fun context ->
      context.Keeper_tool_call_log_context.keeper_turn_id)
  in
  let descriptors = Keeper_capability_surface.descriptors capability_surface in
  (* Validate the immutable schemas before replaying any approved effect. *)
  let rec validate_descriptors = function
    | [] -> Ok []
    | (descriptor : Keeper_tool_descriptor.t) :: rest ->
      let name = match Keeper_tool_descriptor.keeper_model_names descriptor with
        | name :: _ -> name | [] -> descriptor.internal_name in
      let* schema =
        Keeper_schema_observation.with_definition descriptor (fun () ->
          Keeper_descriptor_schema.for_descriptor descriptor)
        |> Result.map_error (fun detail -> Tool_bridge.Invalid_tool_schema { name; detail })
      in
      let+ rest = validate_descriptors rest in
      (descriptor, schema) :: rest
  in
  let* validated_descriptors = validate_descriptors descriptors in
  (* The Skill catalog and the list setting come from the same frozen surface. *)
  let skill_catalog = Keeper_capability_surface.skill_catalog capability_surface in
  let instruction_skills =
    Keeper_instruction_skill.instruction_skills_of_catalog skill_catalog
  in
  (* How the turn finds a Skill comes from its frozen Skill snapshot. Skills
     without that setting are an error, never a default. *)
  let* listed_instruction_skills =
    Keeper_instruction_skill.listing
      ~available_list:
        (Keeper_capability_surface.skill_available_list capability_surface)
      instruction_skills
  in
  let* () =
    match listed_instruction_skills with
    | None -> Ok ()
    | Some (_, _) ->
      let+ _ = Keeper_instruction_skill.instruction_skill_schema_tool () in
      ()
  in
  (* PR-3b (#11611 part 1): replace eager [Keeper_turn_sandbox_runtime]
     instances with a factory. in_playground and the runtime cache key need
     the call site's [cwd], which is unknown at turn start, so the factory
     defers creating the runtime until a call site supplies it.

     The profile itself is not deferred in any meaningful sense:
     [Keeper_sandbox_runner.effective_sandbox_profile] takes only [~meta] and
     projects [meta.sandbox_profile], so every call in this turn gets the same
     answer from the [meta] the factory was created with.

     The caller made it and owns its end. The replay below can already start a
     container, and a turn that stops there never gets the [cleanup] of this
     bundle. *)
  let turn_sandbox_factory = Some turn_sandbox_factory in
  (* While the judges may not read what the calls gave back, it is neither masked for them
     nor kept in the row of a waiting call. *)
  let for_judge ?tool_description context =
    if File_setting.(read judge_reads_instructions_and_results)
    then
      Keeper_gate_causal_context.for_judge
        ~base_path:config.base_path
        ~keeper_name:meta.name
        ?tool_description
        context
    else Keeper_gate_causal_context.snapshot context
  in
  let gate_context_provider = Option.map (fun context () -> for_judge context) gate_context in
  (* Host replay binds each source to its own execution and stops at the first
     repair. *)
  let gate_replay_inputs =
    Keeper_gate_replay.replay_resolution_inputs
      ~config ~meta ~publication_recovery ~turn_sandbox_factory ~release_post
      ?gate_context:gate_context_provider hitl_resolutions
  in
  (* The approvals of the calls that the Keeper makes itself in this turn. A
     reviewed call finds its own among them. *)
  let held_grants =
    List.filter_map
      (fun input ->
         match Keeper_gate_replay.input_replay_execution input with
         | Some { outcome = Keeper_gate_replay.Not_applicable; _ } ->
           Keeper_gate.cycle_grant_of_resolution (Keeper_gate_replay.input_resolution input)
         | None
         | Some { outcome = (Keeper_gate_replay.Applied _ | Applied_with_warning _
                            | Failed _ | Indeterminate _ | Repair_required _
                            | Resolution_absent _); _ } -> None)
      gate_replay_inputs
  in
  (* Any other call takes an approval only when the turn was told of no other. *)
  let gate_grant =
    match gate_replay_inputs, held_grants with
    | [ _ ], [ grant ] -> Some grant
    | ([] | _ :: _), ([] | _ :: _) -> None
  in
  let record_gate_result = Option.map Keeper_gate_causal_context.record gate_context in
  (* For a tool that the model reaches without [Keeper_tools_agent_core_handler],
     which writes down the calls of the others. *)
  let with_recorded_calls (tool : Agent_core.Tool.t) =
    match record_gate_result with
    | None -> tool
    | Some record ->
      let operation = tool.schema.name in
      Agent_core.Tool.map_handler
        (fun handler env input ->
           let answer = handler env input in
           let disposition =
             match answer with
             | Ok (_ : Agent_core.Types.tool_output) -> Tool_result.Completed ()
             | Error (_ : Agent_core.Types.tool_error) -> Tool_result.Failed ()
           in
           record (Keeper_gate_causal_context.answered_call ~operation ~input answer disposition);
           answer)
        tool
  in
  (* A post ends the turn because it is the turn's answer. A conversation that
     takes no posts, such as a Slack guest's, is not answered that way: a post
     from there goes somewhere else, and the turn goes on after it to the final
     text the guest gets. *)
  let a_post_ends_the_turn =
    Result.is_ok (Keeper_chat_writer.takes_posts ~keeper_name:meta.name continuation_channel)
  in
  (* Every descriptor authorized by this caller is materialized through the
     canonical Keeper handler. A Keeper turn supplies its frozen Tool Group
     surface; bounded internal roles supply their own closed typed subset. *)
  (* The bundle lives for exactly one Agent run. Its typed tool-boundary
     state is request-scoped and observed by the AGENT_CORE tool-boundary probe only
     after the whole tool batch and checkpoint sink have completed. A generic
     deferred tool transition retains the existing durable-stimulus checkpoint;
     only a typed external-effect defer stops the provider loop until Gate's
     durable resolution wakes a later turn. An already-applied connector replay
     seeds this same state from its producer-owned receipt, so finalization does
     not mistake the post-effect continuation for another visible reply. A
     resumed native call returns the recorded result of a wait without running
     its handler, so the waits its journal holds are marked below. A
     terminal completion supersedes a defer in the same batch; a proven terminal
     failure dominates every state regardless of callback order. Failure is
     sticky so its first detail remains authoritative. *)
  let terminal_effect_state =
    Atomic.make
      (if a_post_ends_the_turn
       then initial_terminal_effect_state gate_replay_inputs
       else Keeper_tools_agent_core.Terminal_effect_open)
  in
  (* Skills, attached services and the loader come with the full set only. *)
  let full_masc_tools =
    Keeper_masc_tools.is_full (Keeper_meta_contract.masc_tools meta)
    && Keeper_masc_tools.is_full (Keeper_capability_surface.masc_tools capability_surface)
  in
  (* Freeze the same profile selection in the discovery handlers and in the
     service wrappers. A deferred schema is still discoverable by name. *)
  let identity_offered =
    match identity_surface with
    | Some surface when full_masc_tools -> surface.Keeper_tools_agent_core.offered
    | None | Some _ -> []
  in
  let capability_surface =
    Keeper_capability_surface.with_attached_tools capability_surface
      (List.map (fun (o : Keeper_identity_tools.offered_tool) -> o.schema) identity_offered)
  in
  let mark_deferred_tool_result () =
    ignore
      (Atomic.compare_and_set
         terminal_effect_state
         Terminal_effect_open
         Deferred_tool_result)
  in
  let mark_external_effect_deferred ~approval_id =
    Option.iter (fun id -> Option.iter (fun record -> record id) on_gate_deferred) approval_id;
    (* A generic deferred transition may precede the Gate result in one AGENT_CORE
       batch. The external effect owns the user-facing terminal projection, so
       it must promote that generic state rather than being hidden by it. *)
    let rec transition () =
      match Atomic.get terminal_effect_state with
      | External_effect_deferred
      | Terminal_effect_completed _
      | Terminal_effect_failed _ ->
        ()
      | (Terminal_effect_open | Deferred_tool_result) as current ->
        if
          not
            (Atomic.compare_and_set
               terminal_effect_state
               current
               External_effect_deferred)
        then transition ()
    in
    transition ()
  in
  let mark_terminal_effect_completed receipt =
    let rec transition () =
      match Atomic.get terminal_effect_state with
      | Terminal_effect_failed _ -> ()
      | Terminal_effect_completed held as current ->
        (* A turn can ask for several waits, and each success tells the model
           the turn waits for that request. They join the receipt that is held,
           so every request a call accepted is recorded. Any other pair keeps
           the first terminal effect. *)
        (match Keeper_tool_execution.merge_receipt_waits ~held ~incoming:receipt with
         | None -> ()
         | Some merged ->
           if
             not
               (Atomic.compare_and_set
                  terminal_effect_state
                  current
                  (Terminal_effect_completed merged))
           then transition ())
      | ( Terminal_effect_open
        | Deferred_tool_result
        | External_effect_deferred ) as current ->
        if
          not
            (Atomic.compare_and_set
               terminal_effect_state
               current
               (Terminal_effect_completed receipt))
        then transition ()
    in
    transition ()
  in
  List.iter
    (fun request_id ->
       mark_terminal_effect_completed
         (Keeper_tool_execution.Receipt_wait_requested { first = request_id; later = [] }))
    accepted_receipt_waits;
  let mark_terminal_effect_failed failure =
    let rec transition () =
      match Atomic.get terminal_effect_state with
      | Terminal_effect_failed _ -> ()
      | ( Terminal_effect_open
        | Deferred_tool_result
        | External_effect_deferred
        | Terminal_effect_completed _ ) as current ->
        if
          not
            (Atomic.compare_and_set
               terminal_effect_state
               current
               (Terminal_effect_failed failure))
        then transition ()
    in
    transition ()
  in
  let mark_completed_terminal_externalization_failed
      error
    =
    terminal_externalization_failure
      (Atomic.get terminal_effect_state)
      error
    |> Option.iter mark_terminal_effect_failed
  in
  (* The handler dispatches with
     [~name:descriptor.internal_name] so all telemetry SSOT remains internal;
     exactly one projected Tool.schema.name is model-visible.
     the descriptor-owned typed translation reshapes the LLM's payload before dispatch;
     [descriptor.input_schema] provides the LLM-facing schema. *)
  let descriptor_tool_rows =
    List.concat_map
      (fun ((descriptor : Keeper_tool_descriptor.t), schema) ->
         let internal = descriptor.internal_name in
         (* A static declaration holds even when a hook normalizes the input.
            Input-dependent or missing declarations remain effect-possible. *)
         let call_effect =
           match Keeper_tool_descriptor.readonly_static_hint descriptor with
           | Some true -> Agent_core.Tool.(Always Read_only)
           | Some false | None -> Agent_core.Tool.(Always Effect_possible)
         in
         let agent_core_descriptor =
           match descriptor.execution with
           | Keeper_tool_descriptor.Ordinary Keeper_tool_descriptor.Serial ->
             Some
               (Agent_core.Tool.ordinary_descriptor ~call_effect Agent_core.Tool_contract.Serial)
           | Keeper_tool_descriptor.Ordinary Keeper_tool_descriptor.Concurrent ->
             Some
               (Agent_core.Tool.ordinary_descriptor ~call_effect
                  Agent_core.Tool_contract.Concurrent)
           | Keeper_tool_descriptor.Terminal ->
             Some
               (if a_post_ends_the_turn
                then
                  Agent_core.Tool.terminal_descriptor
                    Agent_core.Tool_contract.Effect_outcome_unknown
                else
                  Agent_core.Tool.ordinary_descriptor ~call_effect
                    Agent_core.Tool_contract.Serial)
         in
         let on_completed, on_failed, on_externalization_error =
           match descriptor.execution with
           | Keeper_tool_descriptor.Terminal ->
             ( Some
                 (function
                   | Some receipt ->
                     if a_post_ends_the_turn then mark_terminal_effect_completed receipt
                   | None ->
                     mark_terminal_effect_failed
                       { failure_class = Tool_result.Runtime_failure
                       ; effect_disposition = Tool_result.Effect_outcome_unknown
                       ; detail =
                           Keeper_terminal_effect_detail.Terminal_tool_receipt_missing
                             { internal_tool_name = internal }
                       })
             , Some mark_terminal_effect_failed
             , Some mark_completed_terminal_externalization_failed )
           | Keeper_tool_descriptor.Ordinary
               (Keeper_tool_descriptor.Serial | Keeper_tool_descriptor.Concurrent) ->
             ( receipt_wait_on_completed
                 ~mark_terminal_effect_completed
                 ~mark_terminal_effect_failed
                 descriptor
             , Some
                 (ordinary_on_failed
                    ~mark_terminal_effect_failed
                    descriptor.runtime_handler)
             , None )
         in
         Keeper_tool_descriptor.keeper_model_names descriptor
         |> List.map (fun model_name ->
             let make_h ?prepared_file
                 ?(call_source_context = source_context)
                 ?(call_gate_context = gate_context_provider)
                 ?(call_record_gate_result = record_gate_result) () =
               Keeper_tools_agent_core_handler.make_keeper_tool_handler
                 ~capability_surface
                 ~name:internal
                 ~descriptor
                 ~model_name
                 ~input_schema:descriptor.input_schema
                 ~config
                 ~meta
                 ~publication_recovery
                 ~ctx_snapshot
                 ~keeper_turn_id
                 ~source_context:call_source_context
                 ?prepared_file
                 ?turn_sandbox_factory
                 ?clock
                 ?continuation_channel
                 ~principal
                 ~release_post
                 ?gate_context:call_gate_context
                 ?gate_grant
                 ?execution_scope
                 ?record_gate_result:call_record_gate_result
                 ?on_completed
                 ~on_deferred:mark_deferred_tool_result
                 ~on_external_effect_deferred:mark_external_effect_deferred
                 ?on_failed
                 ()
             in
             let bridge h =
               Tool_bridge.agent_core_tool_of_schema_with_execution_env
               ~base_path:config.base_path
               ?answer_reader:(Keeper_tool_answer.answer_reader descriptor.runtime_handler)
               ~model_projection:(model_projection_for_call descriptor.model_output_projection)
               ?on_externalization_error
               ~schema
               (fun execution_env input ->
                 (* The handler is told the projection its result will cross,
                    asked the same way the bridge asks, so a handler that
                    pages its output fills what this lane carries inline. *)
                 h
                   ?agent_core_invocation:
                     (Agent_core.Tool.Execution_env.invocation execution_env)
                   ?result_projection:(Some (model_projection_for_call descriptor.model_output_projection ()))
                   input)
             in
             let ordinary = bridge (make_h ()) in
             let agent_core_descriptor =
               let changes_a_file =
                 descriptor.runtime_handler = Keeper_tool_descriptor.Tool_edit_file
                 || descriptor.runtime_handler = Keeper_tool_descriptor.Tool_write_file
               in
               if not changes_a_file then agent_core_descriptor
               else
                 let prepare ~sw input =
                   let original_source = source_context () in
                   let source_matches = match original_source with
                     | None -> false
                     | Some source ->
                       source.agent_name = Some meta.name
                       && source.trace_id = Some (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                       && source.task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id
                       && Option.is_some source.keeper_turn_id in
                   if not source_matches then Ok None
                   else
                     match Keeper_tool_descriptor_resolution.prepare_model_input_for_descriptor
                         ~tool_name:model_name descriptor ~input with
                     | Error _ -> Ok None
                     | Ok args ->
                       (* The ordinary Serial path retains real validation/path
                          failure telemetry and load receipt consumption. *)
                       (match Keeper_tool_filesystem_runtime.prepare_file ~sw ~config ~meta ~args with
                        | Error _ | Ok None -> Ok None
                        | Ok (Some prepared_file) ->
                          let handler execution input =
                            let causal = Option.map Keeper_gate_causal_context.fork gate_context in
                            let call_gate_context = Option.map
                                (fun context () -> for_judge context) causal in
                            let call_record_gate_result = Option.map (fun context call ->
                              Keeper_gate_causal_context.record context call;
                              Option.iter (fun record -> record call) record_gate_result) causal in
                            let h = make_h ~prepared_file
                                ~call_source_context:(fun () -> original_source)
                                ~call_gate_context ~call_record_gate_result () in
                            let adapted = bridge h in
                            adapted.Agent_core.Tool.handler execution input
                          in
                          match Keeper_tool_filesystem_runtime.prepared_file_scopes prepared_file with
                          | scope :: additional_scopes ->
                            Ok (Some (Agent_core.Tool.scoped_call ~scope ~additional_scopes handler))
                          | [] -> invalid_arg "prepared file producer returned no file footprint")
                 in
                 Some (Agent_core.Tool.ordinary_descriptor_scoped
                   ~call_effect:(Agent_core.Tool.effect_contract ordinary) ~prepare)
             in
             ( Agent_core.Tool.of_schema ?descriptor:agent_core_descriptor
                 ordinary.schema ordinary.handler
             (* A descriptor's [defer_loading] lives in the TOML named for its
                internal name, while the model may know the tool by a public
                name ([BrowserRead] for [masc_browser_read]). Taken here, where
                the descriptor is in hand, rather than looked up again by the
                model name, which answered Always_loaded for every such tool. *)
             , Keeper_tool_descriptor.declared_loading descriptor
             , runtime_media_gate_of_descriptor descriptor )))
      validated_descriptors
  in
  let descriptor_tools_with_loading =
    List.map (fun (tool, loading, _) -> tool, loading) descriptor_tool_rows
  in
  (* Keep the actual canonical callable identities beside their typed media gate.
     No public name or description is used to classify vision or image-generation tools. *)
  let gated_tools gate =
    List.filter_map
      (fun (tool, _, row_gate) -> if row_gate = gate then Some tool else None)
      descriptor_tool_rows
  in
  let vision_read_tools = gated_tools Requires_vision_input in
  let fallback_vision_tools = gated_tools Fallback_vision_only in
  let image_generator_tools = gated_tools Requires_image_generator in
  let attached_service_tools = gated_tools Requires_attached_service in
  let descriptor_tools = List.map fst descriptor_tools_with_loading in
  let* skill_tools_with_loading =
    if not full_masc_tools
    then Ok []
    else
      match listed_instruction_skills with
      | None -> Ok []
      | Some (available_list, skills) ->
        let+ tool =
          Keeper_instruction_skill.make_instruction_skill_tool
            ~config
            ~keeper_name:meta.name
            ~assess_applicability:(fun ~reference ~body ->
              let context =
                Option.map
                  (fun context () ->
                     let turn = Keeper_gate_causal_context.snapshot context in
                     turn_sent_outside
                       ~config
                       ~keeper_name:meta.name
                       (turn.Keeper_gate.snapshot ()))
                  gate_context
              in
              System_one_skill_applicability.assess
                ?clock
                ~keeper_id:meta.name
                ~context
                ~reference
                ~body
                ())
            ~available_list
            ~instruction_skills:skills
            ~skill_row_for_name:
              (Keeper_capability_surface.skill_row_for_name capability_surface)
            ~outside_selection_skills:
              (Keeper_instruction_skill.instruction_skills_of_catalog
                 (Keeper_capability_surface.skill_outside_selection capability_surface))
            ()
        in
        let loading =
          Tool_loading_declarations.required Keeper_instruction_skill.skill_tool_name
        in
        let projection =
          Tool_output.Inline_up_to { maximum_bytes = Common.max_tool_result_wire_bytes }
        in
        (* It does not pass [Keeper_tool_runtime.handle], so it records its
           result's writers itself. *)
        let tool =
          Keeper_tool_entry.recorded_tool ~config ~meta Keeper_tool_effect.skill_reader tool
          |> with_recorded_calls
        in
        [ tool, loading, projection ]
  in
  let skill_tools = List.map (fun (tool, _, _) -> tool) skill_tools_with_loading in
  (* Identity tools are external effects by definition; they join the turn
     only behind the durable Gate, irrespective of provider annotations. The
     cycle's one-shot grant threads through so an approved exact call can be
     spent in the woken cycle.

     They reach the model through the listing rather than directly: an
     attached service offers more tools than a request can carry, and the
     Gate wrapper is the same either way. *)
  let gate_wrapped ?(accepts_image_input = false)
        ?(inline_ceiling_bytes = fun () ->
          Tool_output.inline_ceiling_bytes
            (model_projection_for_call Tool_output.default_model_projection ())) offered =
    Keeper_identity_gate.agent_tool
      ?clock
      ~config
      ~meta
      ?continuation_channel
      ?gate_context:gate_context_provider
      ?record_gate_result
      ?gate_grant
      ~accepts_image_input
      ~inline_ceiling_bytes
      offered
  in
  (* Attached tools, as schemas. What the lanes that cannot widen a running
     turn are given: they pin their tool set at process spawn or thread start,
     and that set is part of a resumable session's identity, so a listing
     would name tools they can never make callable. *)
  let identity_agent_tools = List.map (fun offered -> gate_wrapped offered) identity_offered
  in
  let attached_is_deferred =
    match attached_tool_loading with
    | Keeper_types_profile_defaults.Attached_deferred -> true
    | Keeper_types_profile_defaults.Attached_eager -> false
  in
  let split_attached tools =
    if attached_is_deferred then tools, [] else [], tools
  in
  let deferred_identity_tools, eager_identity_tools =
    split_attached identity_agent_tools
  in
  (* What the model is shown by name instead of by schema.

     Two sources, one answer. An attached tool is held back by default: a
     Keeper is handed its services' entire lists, 145 tools and 142,257 bytes
     on the Keeper the RFC measured. A built-in is held back when its own
     [config/tools/<name>.toml] declares [defer_loading = true] -- of 89
     built-ins on one Keeper, 33 went a whole day uncalled, 21,601 bytes
     charged to every request of every turn. A Lane Add-on export has no tool
     file and is held back like an attached tool.

     The listing does not record which source a tool came from, and the model
     is not told. Holding a tool back is a property of the tool. *)
  let deferrable = function
    (* Without the full set the turn has no loader, so a tool held back could
       never be called. *)
    | Tool_definition_toml.Deferrable -> full_masc_tools
    | Tool_definition_toml.Always_loaded -> false
  in
  let deferred_builtin_tools, always_loaded_builtin_tools =
    (* Both families, each paired with its declaration where it was built: a
       descriptor's from [config/tools/<internal name>.toml] (a Lane Add-on
       export has no file and is deferrable), and the Skill reader's from its
       own tool file. Splitting only the descriptors would
       leave a [defer_loading = true] that nothing honours and nothing
       reports -- a declaration is either read wherever it can be written or
       it is a trap. *)
    let split tools_with_loading =
      let deferred, loaded =
        List.partition
          (fun ((_ : Agent_core.Tool.t), loading) -> deferrable loading)
          tools_with_loading
      in
      List.map fst deferred, List.map fst loaded
    in
    let deferred_descriptors, loaded_descriptors = split descriptor_tools_with_loading in
    let deferred_skill_tools, loaded_skill_tools =
      split (List.map (fun (tool, loading, _) -> tool, loading) skill_tools_with_loading)
    in
    deferred_descriptors @ deferred_skill_tools, loaded_descriptors @ loaded_skill_tools
  in
  let deferred_entry tool =
    { Keeper_identity_tool_search.tool
    ; summary = Keeper_identity_tool_search.summary_of tool.Agent_core.Tool.schema.description
    }
  in
  let identity_listing_data =
    if not full_masc_tools
    then None
    else
      match identity_surface with
    | None -> None
    | Some surface ->
      let deferred_identity_receipts =
        if not attached_is_deferred
        then []
        else
          List.map2
            (fun (offered : Keeper_identity_tools.offered_tool) (tool : Agent_core.Tool.t) ->
               { Keeper_tool_load_receipts.source = Keeper_tool_load_receipts.Attached
                    { provider_id = offered.provider.id
                    ; endpoint = offered.provider.mcp_url
                    ; remote_name = offered.remote_name
                    }
               ; schema = tool.schema })
            identity_offered identity_agent_tools
      in
      let receipt_surface =
          deferred_identity_receipts
           @ List.map (fun (tool : Agent_core.Tool.t) ->
               { Keeper_tool_load_receipts.source = Keeper_tool_load_receipts.Builtin
               ; schema = tool.schema }) deferred_builtin_tools
      in
      (* Without a base path there is no compaction store to read, so the
         epoch never moves and a load lives until its Task, trace or surface
         changes. A workspace Keeper always runs with its base path. *)
      let current_compaction_epoch () =
        if String.equal (String.trim config.base_path) ""
        then Keeper_tool_load_receipts.No_epoch
        else
          match
            Keeper_compaction.latest_anchor
              ~keepers_dir:
                (Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
              ~keeper_id:meta.name
          with
          | Ok None -> Keeper_tool_load_receipts.No_epoch
          | Ok (Some anchor) -> Keeper_tool_load_receipts.Epoch anchor.Keeper_compaction.epoch_id
          | Error err ->
            Log.Keeper.warn
              ~keeper_name:meta.name
              "compaction store unreadable; tool loads may not be carried past this turn: %s"
              (Keeper_compaction.store_error_to_string err);
            Keeper_tool_load_receipts.Unreadable
      in
      let receipts =
        Keeper_tool_load_receipts.create
          ~restored:surface.load_receipts
          ~trace_id:meta.runtime.trace_id
          ~task_id:meta.current_task_id
          ~keeper_turn:surface.keeper_turn_id
          ~current_compaction_epoch
          ~current_task_id:(fun () ->
            match
              Keeper_owner_registry.get
                ~base_path:config.base_path ~keeper_name:meta.name
            with
            | Error error ->
              Error (Keeper_owner_registry.lookup_error_to_string error)
            | Ok owner ->
              (match (Keeper_owner.projection owner).meta with
               | None -> Error "Keeper metadata is absent"
               | Some current -> Ok current.current_task_id))
          ~surface:receipt_surface
      in
      let history_carry_tail =
        if String.equal (String.trim config.base_path) ""
        then surface.Keeper_tools_agent_core.history
        else (
          let keepers_dir =
            Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
          in
          let history = surface.Keeper_tools_agent_core.history in
          match
            Keeper_compaction.live_history_after_latest_anchor
              ~keepers_dir
              ~keeper_id:meta.name
              history
          with
          | Ok tail -> tail
          | Error err ->
            Log.Keeper.warn
              ~keeper_name:meta.name
              "compaction store unreadable; tools carry from the whole history: %s"
              (Keeper_compaction.store_error_to_string err);
            history)
      in
      let conversation =
        Keeper_identity_tool_search.conversation_of_history history_carry_tail
      in
      Some (surface, receipts, conversation)
  in
  let listings = ref [] in
  let make_identity_listing ?held_schemas ?(identity_tools = deferred_identity_tools)
        ?(placement_policy = Keeper_identity_tool_search.History_carry)
        ~admitted ~carried () =
    match identity_listing_data with
    | None -> None
    | Some (surface, receipts, conversation) ->
      let deferred = List.map deferred_entry (identity_tools @ deferred_builtin_tools) in
      let listing = Keeper_identity_tool_search.make ~placement_policy ~carried ?held_schemas
        ~keeper_name:meta.Keeper_meta_contract.name
        { Keeper_identity_tool_search.deferred = List.filter
            (fun (entry : Keeper_identity_tool_search.deferred) -> admitted entry.tool) deferred
        ; agent_cell = surface.Keeper_tools_agent_core.agent_cell
        ; conversation =
            (match placement_policy with
             (* Native reference admission is recomputed by Agent_turn from the
                exact projected request. This initial view supplies only the
                eager tools, never a reference retained by canonical history. *)
             | Keeper_identity_tool_search.Tool_references ->
               Keeper_identity_tool_search.no_conversation
             | Keeper_identity_tool_search.History_carry -> conversation)
        ; receipts
        } in
      (* The listing tells what attached services say of their tools, and it
         does not pass [Keeper_tool_runtime.handle]. *)
      let listing =
        Option.map
          (fun (listing : Keeper_identity_tool_search.placement) ->
             { listing with
               tool =
                 Keeper_tool_entry.recorded_tool
                   ~config
                   ~meta
                   Keeper_tool_effect.tool_search
                   listing.tool
                 |> with_recorded_calls
             })
          listing
      in
      Option.iter (fun listing -> listings := listing :: !listings) listing;
      listing
  in
  let identity_listing = make_identity_listing ~admitted:(fun _ -> true) ~carried:[] () in
  (* The lanes that cannot widen a turn get every tool as a schema: holding
     one back there would name a tool nothing can load. *)
  let always_loaded = always_loaded_builtin_tools in
  let tools = descriptor_tools @ skill_tools @ identity_agent_tools in
  let offered_names =
    List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) tools
    @ (match identity_listing with
       | None -> []
       | Some listing -> [listing.Keeper_identity_tool_search.tool.schema.name]) in
  (* Runtime admission reserves static host tools. Attached-service tools are
     known only here, so finish collision admission before publishing either
     lane's bundle. A policy and a callable must never resolve the same name
     to different owners. *)
  let times_offered = Hashtbl.create (List.length offered_names) in
  List.iter (fun name ->
    Hashtbl.replace times_offered name
      (1 + Option.value (Hashtbl.find_opt times_offered name) ~default:0)) offered_names;
  List.iter (fun (descriptor : Keeper_tool_descriptor.t) ->
    match Keeper_tool_descriptor.addon_exports descriptor.runtime_handler with
    | _ :: _ ->
        let name = descriptor.public_name in
        if Hashtbl.find_opt times_offered name <> Some 1 then
          invalid_arg ("Lane Add-on tool collides with the assembled Keeper surface: " ^ name)
    | [] -> ()) descriptors;
  let result_bounds =
      (* The bound each result is held to on an official-client lane, read
         off the projection applied there (see [model_projection_for_call]):
         a descriptor's own, which every model name it answers to crosses,
         and for the Skill reader the wire ceiling stated where its tool is
         built above. Attached-service
         text is externalized, but native image bytes are not bounded by that
         text threshold, so those tools truthfully leave the result unbounded. *)
      List.concat_map
        (fun (descriptor : Keeper_tool_descriptor.t) ->
           let bound =
             match descriptor.model_output_projection with
             | Tool_output.Store_above _ ->
               Runtime_execution.claude_code_inline_result_bytes
             | Tool_output.Inline_up_to _ as projection ->
               Tool_output.inline_ceiling_bytes projection
           in
           List.map
             (fun model_name -> model_name, bound)
             (Keeper_tool_descriptor.keeper_model_names descriptor))
        descriptors
      @ List.map
          (fun (tool, _, projection) ->
             ( tool.Agent_core.Tool.schema.name
             , Tool_output.inline_ceiling_bytes projection ))
          skill_tools_with_loading
  in
  let agent_core_view ~admitted ~eager_attached ~deferred listing =
    List.filter admitted always_loaded
    @ eager_attached
    @ (match listing with
       | None ->
         (* Without a callable loader, keep every admitted schema eager. *)
         deferred
       | Some listing ->
         listing.Keeper_identity_tool_search.tool :: listing.already_used)
  in
  let placement deferred = function
    | None -> No_listing
    | Some (listing : Keeper_identity_tool_search.placement) ->
      let is_carried = Set_util.mem_of_list
          (List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) listing.already_used) in
      Listing {
        deferred_builtin_names = List.filter_map (fun (tool : Agent_core.Tool.t) ->
          if is_carried tool.schema.name then None else Some tool.schema.name) deferred}
  in
  let project_for_runtime ~runtime ~carried : model_tool_surface =
    let accepts_image_input = Runtime_agent.runtime_accepts_image_input ~runtime in
    (* A runtime model declaration may enable the input admission view while
       the selected catalog row still withholds images on the API wire. This
       attached result must satisfy both, or its bytes would be replaced by
       the serializer's omitted-image text after the service already ran. *)
    let accepts_identity_image_input = accepts_image_input &&
      match runtime.Runtime_instance.execution with
      | Runtime_execution.Agent_core sealed ->
        (Runtime_agent.provider_caps_of_config
           (Runtime_account_access.api_declaration sealed)).supports_image_input
      | Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _
      | Runtime_execution.Acp _ -> true
    in
    let image_admission =
      if accepts_image_input
      then Image_input_admitted else Image_input_unavailable
    in
    let image_generation_admitted =
      Runtime_agent.has_image_generator ~active_runtime:runtime ()
    in
    (* These closures belong to this materialized candidate. A later attempt
       can build another view while an earlier call keeps its original image
       admission and text ceiling. The deferred loader uses these same tools;
       carried names resolve to its new entries, never to old callables. *)
    let inline_ceiling = Runtime_execution.tool_result_inline_ceiling_bytes runtime.Runtime_instance.execution in
    let identity_tools = List.map
      (gate_wrapped ~accepts_image_input:accepts_identity_image_input
         ~inline_ceiling_bytes:(fun () -> inline_ceiling))
      identity_offered in
    let deferred_attached, eager_attached = split_attached identity_tools in
    let mem_phys tool list = List.exists (fun candidate -> candidate == tool) list in
    let admitted tool =
      if mem_phys tool vision_read_tools then accepts_image_input
      else if mem_phys tool fallback_vision_tools then not accepts_image_input
      else if mem_phys tool image_generator_tools then image_generation_admitted
      else if mem_phys tool attached_service_tools then identity_offered <> []
      else true
    in
    let deferred = List.filter admitted deferred_builtin_tools in
    let tools = List.filter admitted (descriptor_tools @ skill_tools @ identity_tools) in
    let held_schemas = List.map (fun (tool : Agent_core.Tool.t) -> tool.schema) tools in
    let placement_policy =
      match runtime.Runtime_instance.execution with
      | Runtime_execution.Agent_core sealed ->
        if Llm_provider.Provider_config.supports_deferred_tool_loading
            (Runtime_account_access.api_declaration sealed)
        then Keeper_identity_tool_search.Tool_references
        else Keeper_identity_tool_search.History_carry
      | Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _
      | Runtime_execution.Acp _ -> Keeper_identity_tool_search.History_carry
    in
    let listing = make_identity_listing ~placement_policy ~held_schemas
      ~identity_tools:deferred_attached ~admitted ~carried () in
    let is_offered = Set_util.mem_of_list
        (List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) tools) in
    assemble_model_tool_surface
      ~image_admission ~tools
      ~agent_core_tools:(agent_core_view ~admitted ~eager_attached ~deferred listing)
      ~on_demand_tool_names:(List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name)
        (deferred @ deferred_attached))
      ~result_bounds:(List.filter (fun (name, _) -> is_offered name) result_bounds)
      ~listing:(placement deferred listing)
    |> with_image_generation_admitted image_generation_admitted
  in
  Ok { tools
  ; agent_core_tools = agent_core_view ~admitted:(fun _ -> true)
      ~eager_attached:eager_identity_tools ~deferred:deferred_builtin_tools identity_listing
  ; on_demand_tool_names =
      (* What an official client holds back: the same built-ins the Agent
         Core lane puts behind its listing, and any deferred attached-service
         tools. *)
      List.map
        (fun (tool : Agent_core.Tool.t) -> tool.Agent_core.Tool.schema.name)
        (deferred_builtin_tools @ deferred_identity_tools)
  ; result_bounds
  ; listing = placement deferred_builtin_tools identity_listing
  ; project_for_runtime
  ; cleanup =
      (fun () ->
        (* Turn end on both the ordinary and the raised path -- this thunk is
           what [run_with_setup_cleanup] guarantees -- which is the only point
           where "the listing found nothing usable" is still answerable.
           Before the sandbox release rather than after: this reads two lists
           and writes a log line, and releasing a runtime can raise, which
           would take the reading with it. *)
        List.iter
          (fun (listing : Keeper_identity_tool_search.placement) ->
             let (_ : Keeper_identity_tool_search.turn_discovery) =
               listing.Keeper_identity_tool_search.observe_turn ()
             in
             ())
          (List.rev !listings);
        Option.iter Keeper_sandbox_factory.cleanup turn_sandbox_factory)
  ; terminal_effect_state = (fun () -> Atomic.get terminal_effect_state)
  ; gate_replay_inputs
  ; gate_outside_text =
      (fun ~live review ->
        (* Every other effect is the host's own word for what the call does. Beside it a
           description only gives the judge new doubts. *)
        let tool_description =
          match Keeper_outside_text.effect_kind review with
          | Outside_text_laws.Writes_outside ->
            let called = Keeper_outside_text.tool_name review in
            List.find_map
              (fun (tool : Agent_core.Tool.t) ->
                 if String.equal tool.schema.name called
                 then Some tool.schema.description
                 else None)
              tools
          | Within | Answers_here | Posts_elsewhere | Hands_off | Persists | Sends_to_network
          | Runs_code -> None
        in
        Keeper_outside_text.gate review ?live ~cycle_grants:held_grants
          ~causal_context:(Option.map (for_judge ?tool_description) gate_context)
          ~on_deferred:mark_external_effect_deferred ())
  ; turn_sandbox_factory
  }
;;

module For_testing = struct
  let make_tool_bundle
        ~config
        ~meta
        ~publication_recovery
        ~ctx_snapshot
        ?clock
        ?continuation_channel
        ?gate_context
        ?hitl_resolutions
        ?on_gate_deferred
        ~capability_surface
        ?turn_ctx_cell
        ?execution_scope
        ()
    =
    make_tool_bundle_for_capability_surface
      ~principal:None
      ~release_post:(fun _ ~draft:_ -> Ok ())
      ~config
      ~meta
      ~publication_recovery
      ~ctx_snapshot
      ?clock
      ?continuation_channel
      ?gate_context
      ?hitl_resolutions
      ?on_gate_deferred
      ?turn_ctx_cell
      ?execution_scope
      ~turn_sandbox_factory:(Keeper_sandbox_factory.create ~config ~meta ())
      ~capability_surface
      ()
    |> Result.get_ok
  ;;

  let make_tools
        ~config
        ~meta
        ~publication_recovery
        ~ctx_snapshot
        ?clock
        ?turn_ctx_cell
        ~capability_surface
        ()
    =
    (make_tool_bundle
       ~config
       ~meta
       ~publication_recovery
       ~ctx_snapshot
       ?clock
       ?turn_ctx_cell
       ~capability_surface
       ())
      .tools
  ;;

  let initial_terminal_effect_state = initial_terminal_effect_state
  let ordinary_on_failed = ordinary_on_failed

  let terminal_externalization_failure =
    terminal_externalization_failure
  ;;
end
