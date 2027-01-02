open Runtime_agent_core_runner
open Keeper_turn_driver_helpers
open Result.Syntax

type output_contract = Keeper_attempt_admission.output_contract =
  | Provider_default
  | Tool_verdict


type named_run_result =
  { run_result : Runtime_agent.run_result
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; selected_runtime_id : string
  ; selected_max_context : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; lane_attempt_index : int
  }

type runtime_attempt =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; supports_request_only_context : bool
  ; retains_outside_in_history : bool
  ; tool_result_inline_ceiling_bytes : int
  ; tool_surface_enabled : bool
  ; usage_report : Runtime_execution.usage_report
  }

let selected_runtime_result ?official_client_settlement (runtime : Runtime_instance.t) ~lane_attempt_index result =
  Result.map
    (fun run_result ->
       { run_result
       ; official_client_settlement
       ; selected_runtime_id = runtime.id
       ; selected_max_context = Runtime_instance.max_context_of_runtime runtime
       ; checkpoint_owner = Runtime_execution.checkpoint_owner runtime.execution
       ; lane_attempt_index
       })
    result
;;

(* Only the returned provider-turn witness establishes that this candidate
   answered. A client count or a restored counter is not that observation. *)
let run_result_answered (run_result : Runtime_agent.run_result) =
  match run_result.Runtime_agent.stop_reason with
  | Runtime_agent.Completed _
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ -> true
  | Runtime_agent.InputRequired _ -> false
;;

type attempted =
  { result : (named_run_result, Agent_core.Error.t) result
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  ; contact : Keeper_attempt_dispatch.contact
  ; composed : Keeper_composed_request.t
  ; returned_at : float option
  ; quota_reset_at : float option
  }

(* The candidate never reached its client or provider. *)
let refused_before_dispatch error =
  { result = Error error
  ; checkpoint_after = None
  ; effect_disposition = Keeper_provider_attempt_effect.No_effect_observed
  ; contact = Keeper_attempt_dispatch.Local
  ; composed = Keeper_composed_request.Not_composed
  ; returned_at = None
  ; quota_reset_at = None
  }
;;

(* Native recovery evidence can close the retry boundary, but cannot erase an
   effect already observed by the selected runtime adapter. *)
let observe_native_attempt
      ?on_request_observation
      binding
      run
      ~ahead
      ~on_model_retry
      ~idx
      ~runtime_id
      candidate
  =
  let observed = ref false in
  (* A single invocation journal includes all of its primary and retry
     requests. Keep its original owner and attribute each wire observation
     and ledger sample to the model active for that particular request. *)
  let active = ref runtime_id in
  let on_retry_runtime (runtime : Runtime_instance.t) =
    active := runtime.id;
    on_model_retry (Keeper_lane_walk.Resolved_runtime runtime)
  in
  let active_id () = !active in
  let on_request_evidence = Option.map (fun observe evidence ->
    observed := true;
    observe {Request_observation.runtime_profile=runtime_id;attempt=idx;evidence})
    on_request_observation in
  let { result
      ; checkpoint_after
      ; effect_disposition
      ; contact
      ; composed
      ; returned_at
      ; quota_reset_at
      } =
    run ?on_request_evidence ~ahead ~on_retry_runtime ~active_id ~idx ~runtime_id candidate in
  (* NDT-OK: local paths with no provider return are timed here before
     synthesizing missing request evidence or emitting a manifest. *)
  let observed_at = match returned_at with
    | Some at -> at
    | None -> Unix.gettimeofday () in
  if not !observed then Option.iter (fun observe ->
    let checkpoint_owner = match candidate with
      | Keeper_lane_walk.Resolved_runtime runtime ->
        Some (Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution)
      | Keeper_lane_walk.Missing_runtime _ -> None in
    observe (Keeper_direct_native_continuation.unreported_request_evidence
      ~binding ~dispatch:(Keeper_attempt_dispatch.turn contact) ~checkpoint_owner)) on_request_evidence;
  (* Only a failure asks what the attempt left behind: the next step rests on
     it, and the answer can take a read of the whole history. *)
  let effect_disposition = match result, binding, effect_disposition with
    | Error _, Some binding, Keeper_provider_attempt_effect.No_effect_observed ->
      Keeper_direct_native_continuation.binding_effect_observation ~binding
    | Ok _, _, _
    | Error _, None, _
    | Error _, Some _, (Keeper_provider_attempt_effect.Effect_attempted
              | Keeper_provider_attempt_effect.Observation_unavailable) -> effect_disposition in
  { Keeper_lane_walk.result
  ; checkpoint_after
  ; effect_disposition
  ; contact
  ; composed
  ; observed_at
  ; quota_reset_at
  }
;;

(* The runtime that ran the native execution this turn goes on with. The walk
   asks before it orders its candidates. Each attempt asks again, because a
   candidate before it can have ended that execution. *)
let native_runtime_of ~history_front = function
  | None -> Ok None
  | Some binding ->
    let* admission =
      Keeper_direct_native_continuation.load ~binding
        ~from:(fun () -> Keeper_turn_history.front_first_message history_front)
      |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
    in
    (match admission with
     | Keeper_direct_native_continuation.No_pending -> Ok None
     | Keeper_direct_native_continuation.Resume resumed ->
       Ok (Some (Keeper_direct_native_continuation.runtime_id resumed))
     | Keeper_direct_native_continuation.Effect_unknown ->
       Error (Agent_core.Error.Internal "native effect outcome requires reconciliation"))
;;

let run_named
    ?continuation_channel
    ~runtime_id
    ?(keeper_name = "")
    ~walk_owner
    ?pre_tool_rejects
    ~base_path
    ~media_store
    ?media_readers
    ~goal
    ?goal_blocks
    ?(goal_metadata = [])
    ~input_source
    ?keeper_turn_ref
    (* Required, not defaulted to "". Three of the runtimes this dispatches to
       -- Codex, Claude Code, Antigravity -- refuse a blank composition in
       [Keeper_official_client_host.prepare_turn], because a blank one runs the
       turn under the vendor's built-in instructions with masc's tool surface
       still attached (#33165). A default that part of the domain rejects is not
       a default: it left 34 cases red across the three official-client suites
       and #33165 fixed one of the five call sites, because an optional
       argument asks nobody. Callers that mean "no system prompt" now say so
       (#33862). *)
    ~system_prompt
    ?(masc_tools = Keeper_masc_tools.Full)
    ?(tools = [])
    ?(loading_plan = Keeper_official_client_host.All_on_demand)
    ~agent_core_tools
    ?project_for_runtime
    ?(tool_requirement = Keeper_required_tools.Optional)
    ?required_native_posture
    ?(initial_messages = [])
    ?(history_front = Keeper_turn_history.starts_whole)
    ?argument_demotion_seed
    ?(this_turn_opening = Keeper_turn_continuity.Opened_after_its_input)
    ?model_input_projection
    ?temperature
    ?(accept = fun (_ : Agent_core.Types.api_response) -> true)
    ?hooks
    ?(approvals : Keeper_tool_approval_gate.protection option)
    ~raw_trace
    ?live_stream_consumer
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?checkpoint_sidecar
    ?(cache_system_prompt = false)
    ?checkpoint_sink
    ?saved_tool_boundary_is_current
    ?context_injector
    ?context
    ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
    ?enable_thinking
    ?cooperative_yield_probe
    ?agent_core_checkpoint
    ?native_binding
    ?(continue_from_checkpoint = false)
    ?event_bus
    ?on_runtime_observation
    ?on_attempt_effect
    ?on_request_wire_observation
    ?on_reply_request
    ?on_request_attribution
    ?official_client_continuation
    ?on_checkpoint_prepared
    ?official_task_reference
    ?direct_scope
    ?official_client_composed_context
    ?on_official_client_tool_boundary
    ?on_client_event
    ?on_official_client_usage_report
    ?on_model_input_window_observation
    ?on_response_observed_model_input
    ?on_refused_model_input
    ?carried_front_seed
    ?runtime_manifest_context
    ?runtime_manifest_append
    ?model_choice
    ?deferred_runtime_lane
    ?on_memory_capacity_refusal
    ?fork_history
    ?on_runtime_attempt
    ?on_model
    ?on_request_observation
    ?on_request_execution_ready
    ?runtime_retry_deferral
    ?checkpoint_progress
    ?attempt_continuation
    ?on_runtime_attempt_error
    ?on_runtime_input_error
    ?on_runtime_lane_terminal_error
    ?on_deferred_runtime_consumed
    ?(output_contract = Provider_default)
    ?provider_config_transform
    ?(caller_lane = Standalone_lane.Keeper_work)
    ?sw
    ?net
    ()
  : (named_run_result, Agent_core.Error.t) result =
  match Keeper_walk_owner.walk_input_pairing walk_owner input_source with
  | Error e -> Error e
  | Ok () ->
  Runtime_response_identity_scope.without_identity (fun () ->
  let live_stream_consumer =
    match live_stream_consumer with
    | Some flag -> flag
    | None -> Option.is_some on_event
  in
  let required_native_posture =
    match walk_owner with
    | Keeper_walk_owner.Fork_walk _ | Keeper_walk_owner.Patch_walk _ -> Some Runtime_native_tools.Native_none
    | Keeper_walk_owner.Fleet_keeper_turn _ | Keeper_walk_owner.Person_keeper_turn _ | Keeper_walk_owner.Person_keeper_guest_turn _ | Keeper_walk_owner.One_shot_walk ->
      required_native_posture
  in
  let masc_tools_enabled = Keeper_walk_owner.delivers_masc_tools walk_owner masc_tools in
  let tools = if masc_tools_enabled then tools else [] in
  let agent_core_tools = if masc_tools_enabled then agent_core_tools else [] in
  let loading_plan =
    if masc_tools_enabled
    then loading_plan
    else Keeper_official_client_host.All_on_demand
  in
  (* A run that serves no chat execution has no owner among the receipts. *)
  let outbox_viewer = match direct_scope with
    | None -> Keeper_client_tool_outbox.Unowned_only
    | Some scope -> Keeper_client_tool_outbox.Owner_and_unowned scope in
  let tool_requirement = match output_contract with
    | Tool_verdict -> Keeper_required_tools.Required
    | Provider_default -> tool_requirement in
  if output_contract = Tool_verdict
     && (Option.is_none (Runtime.get_runtime_by_id runtime_id)
         || Option.is_some deferred_runtime_lane) then
    Error
      (Keeper_review_admission_error.core_error
         (Verifier_runtime_unsuitable
            { detail = "A verifier slot requires a direct runtime binding without a deferred lane" }))
  else
  if continue_from_checkpoint && Option.is_none agent_core_checkpoint then
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig
            { field = "continuation_checkpoint"
            ; detail = "An admitted-input continuation requires its persisted checkpoint"
            }))
  else
  match require_eio ?sw ?net () with
  | Error e -> Error (eio_context_error_to_core_error e)
  | Ok (sw, net) ->
  let front = Keeper_turn_front.create carried_front_seed in
  let reads =
    Keeper_turn_reads.create
      ~keeper_name
      ~base_path
      ~walk_owner
      ~input_source
      ~first_message:(Keeper_turn_history.front_first_message history_front)
      initial_messages
  in
  let manifest =
    Keeper_dispatch_manifest.start
      ?context:runtime_manifest_context
      ?append:runtime_manifest_append
      ()
  in
  let routing_run_id = Keeper_dispatch_manifest.routing_run_id manifest in
  let emit_runtime_manifest = Keeper_dispatch_manifest.emit manifest ~runtime_id in
  (* What this dispatch's checkpoints recorded. The caller passes the value it
     marks from its own sink: only that sink knows whether a write reached the
     canonical checkpoint or was skipped as stale, and its [Ok ()] does not say
     which ([Keeper_agent_run], [Keeper_checkpoint_store.Stale_noop]). A caller
     that marks nothing gets no evidence of a saved tool/context checkpoint,
     so its lane ends a failed last candidate instead of resuming on it. *)
  let checkpoint_progress =
    match checkpoint_progress with
    | Some progress -> progress
    | None -> Keeper_checkpoint_progress.create ()
  in
  let pre_tool_rejects =
    match pre_tool_rejects with
    | Some rejects -> rejects
    | None -> ref []
  in
  let consume_deferred_lane () =
    Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed
  in
  let current_goal_blocks = Option.value goal_blocks ~default:[] in
  let checkpoint_messages =
    Option.fold agent_core_checkpoint ~none:[] ~some:(fun checkpoint ->
      checkpoint.Agent_core.Checkpoint.messages)
  in
  (* A Gate or checkpoint can resume only its retained client. *)
  let continuation_runtime_id =
    Option.map
      (fun (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
         checkpoint.runtime_id)
      official_client_continuation
  in
  let* native_runtime = native_runtime_of ~history_front native_binding in
  let* (candidates : Keeper_walk_candidates.t) =
    Keeper_walk_candidates.choose
      ~keeper_name
      ~walk_owner
      ~output_contract
      ~native_runtime
      ~continuation_runtime_id
      ~resumed:deferred_runtime_lane
      ~consume_resumed:consume_deferred_lane
      ~model_choice
      ~checkpoint_messages
      ~initial_messages
      ~goal_blocks:current_goal_blocks
      runtime_id
  in
  Option.iter
    (fun reason ->
       emit_runtime_manifest
         ~status:"rerouted"
         ~decision:
           (Keeper_runtime_manifest.with_payload_role
              ~payload_role:Keeper_runtime_manifest.Operator_evidence
              (`Assoc
                  [ "routing_action", `String "modality_rerouted"
                  ; "routing_reason", `String reason
                  ]))
         Keeper_runtime_manifest.Runtime_routed)
    candidates.image_reroute;
  let assignment_id =
    match deferred_runtime_lane with
    | Some hint -> hint.Keeper_walk_order.assignment_id
    | None -> runtime_id
  in
  (* The vision delegation must not spend candidates this walk has already
     tried (or the non-vision candidate currently executing). Excluding every
     declared lane candidate up front wrongly suppressed unattempted vision
     candidates sitting later in the lane tail when a non-vision head needed
     mid-turn vision delegation. Track only actually attempted runtime IDs (plus
     the current candidate) and build the attempt's projector against that
     prefix. *)
  let attempted_runtime_ids = ref [] in
  let projectors =
    Keeper_vision_ingest.projectors_for_walk ~base_path ~media_store ~keeper_name ()
  in
  let make_attempt_project_images ~exclude_runtime_ids =
    let project = projectors ~exclude_runtime_ids in
    fun ~mode blocks ->
      (* Exact-lane admission also owns provider selection for image evidence:
         retain unread artifacts, but never dispatch an out-of-lane vision call. *)
      let mode =
        match output_contract with
        | Provider_default -> mode
        | Tool_verdict -> Keeper_vision_ingest.Store_only
      in
      project ~mode blocks
  in
  (* H5 readings belong to the walk. History projections and retained Text
     carriers share raw results, even when the
     selected runtime accepts native documents in other input positions. *)
  let media_projector =
    Keeper_media_reading.projector
      ~base_path
      ?source_reader:(Option.map
        (fun (readers : Keeper_media_reading.source_readers) -> readers.observe) media_readers)
      ~media_store
      ~keeper_name
      ~resolve:
        (Keeper_media_reading.production_readers
           ~base_path
           ~account_request:(Keeper_walk_owner.reading_account_request walk_owner ~keeper_name ~runtime_id))
      ()
  in
  let read_retained_media = Keeper_turn_media.retained_media_reader
      ?source_reader:(Option.map
        (fun (readers : Keeper_media_reading.source_readers) -> readers.read) media_readers)
      ~input_source media_projector in
  let admission_turn =
    { Keeper_attempt_admission.keeper_name
    ; base_path
    ; walk_owner
    ; input_source
    ; output_contract
    ; tool_requirement
    ; required_native_posture
    ; continuation_runtime_id
    ; binds_request_owner = Option.is_some on_request_execution_ready
    ; native_bound = Option.is_some native_binding
    ; caller_lane
    ; provider_config_transform
    ; checkpoint_messages
    ; initial_messages
    ; goal_blocks = current_goal_blocks
    }
  in
  let official_turn =
    { Keeper_official_client_candidate.keeper_name
    ; base_path
    ; walk_owner
    ; input_source
    ; keeper_turn_ref
    ; keeper_turn_id = Keeper_dispatch_manifest.keeper_turn_id manifest
    ; goal
    ; goal_metadata
    ; system_prompt
    ; history_front
    ; model_input_projection
    ; composed_context = official_client_composed_context
    ; continuation_channel
    ; client_continuation = official_client_continuation
    ; task_reference = official_task_reference
    ; fork_history
    ; required_native_posture
    ; pre_tool_rejects
    ; media_store
    ; outbox_viewer
    ; read_retained_media
    ; context_injector
    ; context
    ; event_bus
    ; raw_trace
    ; transforms_provider_config = Option.is_some provider_config_transform
    ; accept
    ; terminal_effect_state
    ; front
    ; reads
    ; emit_runtime_manifest
    ; consume_deferred_lane
    ; on_checkpoint_prepared
    ; on_request_execution_ready
    ; on_request_attribution
    ; on_runtime_observation
    ; on_window = on_model_input_window_observation
    ; on_response = on_response_observed_model_input
    ; on_refused = on_refused_model_input
    ; on_memory_capacity_refusal
    ; on_tool_boundary = on_official_client_tool_boundary
    ; on_client_event
    ; on_usage_report = on_official_client_usage_report
    }
  in
  let agent_core_turn =
    { Keeper_agent_core_candidate.request =
        { Keeper_attempt_context.keeper_name
        ; base_path
        ; front
        ; history_front
        ; argument_demotion_seed
        ; goal
        ; goal_metadata
        ; system_prompt
        ; model_input_projection
        ; media_store
        ; outbox_viewer
        ; read_retained_media
        ; accept
        ; approval_gate = Option.bind approvals (fun guards -> guards.chat)
        ; raw_trace
        ; checkpoint_sidecar
        ; cache_system_prompt
        ; checkpoint_progress
        ; saved_tool_boundary_is_current
        ; context_injector
        ; context
        ; cooperative_yield_probe
        ; past_input_limit = Keeper_walk_deferral.past_input_limit runtime_retry_deferral
        ; on_request_execution_ready
        ; native_binding
        ; sw
        ; net
        ; on_yield
        ; on_resume
        ; agent_ref
        ; on_runtime_observation
        ; on_model_input_window_observation
        ; on_response_observed_model_input
        ; event_bus
        ; manifest
        }
    ; admission = admission_turn
    ; reads
    ; this_turn_opening
    ; candidates = candidates.in_order
    ; attempted = attempted_runtime_ids
    ; undeclared = { temperature; thinking = enable_thinking }
    ; continue_from_checkpoint
    ; checkpoint_sink
    ; prepare_media =
        Keeper_media_reading.prepare
          ?source_reader:(Option.map
            (fun (readers : Keeper_media_reading.source_readers) -> readers.read) media_readers)
          media_projector
    ; emit_runtime_manifest
    ; consume_deferred_lane
    ; on_checkpoint_prepared
    ; on_memory_capacity_refusal
    ; on_request_wire_observation
    ; on_reply_request
    }
  in
  (* Sequential candidate attempt loop. On failure we record a manifest row and
     move to the next candidate; on success we record completion and return. *)
  let run_attempt =
    observe_native_attempt ?on_request_observation native_binding
      (fun ?on_request_evidence ~(ahead : Keeper_walk_standing.ahead) ~on_retry_runtime
           ~active_id ~idx ~runtime_id:attempt_runtime_id candidate ->
      Option.iter
        (fun entry ->
           Log.Keeper.info ~keeper_name
             "%s: the walk calls spare candidate %s for assignment %s: %s"
             keeper_name attempt_runtime_id assignment_id
             (Keeper_lane_walk.spare_entry_to_string entry))
        (Keeper_walk_candidates.spare_entry candidates ~attempted:!attempted_runtime_ids
           attempt_runtime_id);
      if not (List.exists (String.equal attempt_runtime_id) !attempted_runtime_ids)
      then attempted_runtime_ids := attempt_runtime_id :: !attempted_runtime_ids;
      let project_images =
        make_attempt_project_images ~exclude_runtime_ids:!attempted_runtime_ids
      in
      let refuse error =
        consume_deferred_lane ();
        refused_before_dispatch error
      in
      let effect_cell = Keeper_official_client_attempt.Effect_cell.create () in
      let attempt_on_event =
        if live_stream_consumer
        then
          Option.map (Keeper_official_client_attempt.Effect_cell.watch_text effect_cell) on_event
        else on_event
      in
      match native_runtime_of ~history_front native_binding with
      | Error error ->
        { (refused_before_dispatch error) with
          effect_disposition = Keeper_provider_attempt_effect.Observation_unavailable }
      | Ok native_runtime ->
      match candidate with
      | Keeper_lane_walk.Missing_runtime runtime_id ->
        refuse (Keeper_lane_walk.runtime_candidate_missing_error runtime_id)
      | Keeper_lane_walk.Resolved_runtime runtime ->
      let surface =
        Keeper_attempt_admission.surface
          ~masc_tools_enabled
          ?project:project_for_runtime
          ?agent_ref
          ~tools
          ~agent_core_tools
          ~loading_plan
          runtime
      in
      (* Freeze admission with this selected candidate, including tools loaded
         later in the loop. A text-only attempt can recover through the explicit
         analysis tool without a provider error or a second implicit inference. *)
      let image_hooks =
        { Agent_core.Hooks.empty with pre_tool_use = Some
            (Keeper_image_read.admission_hook
               ~accepts_image_input:surface.accepts_image_input) }
      in
      (* The chat hook runs in Keeper_attempt_config for native clients.
         Official clients have no chat callback, including on failover.
         Running both hooks would consume an approval and immediately ask
         again for the same tool call. *)
      let hooks_for (chat : Keeper_tool_approval_gate.t option) =
        let guarded =
          match chat, approvals with
          | Some _, _ | None, None -> hooks
          | None, Some { unattended; _ } ->
            let outer = { Agent_core.Hooks.empty with pre_tool_use = Some unattended } in
            Some (Agent_core.Hooks.compose ~outer
                    ~inner:(Option.value hooks ~default:Agent_core.Hooks.empty))
        in
        Some (match guarded with
          | None -> image_hooks
          | Some inner -> Agent_core.Hooks.compose ~outer:image_hooks ~inner)
      in
      match
        Keeper_attempt_admission.check
          admission_turn
          ~allow_fallback:ahead.has_callable_fallback
          ~native_runtime
          surface
          runtime
      with
      | Error error -> refuse error
      | Ok () ->
      Keeper_walk_owner.with_walk_seat walk_owner ~runtime
        ~has_remaining_candidates:ahead.has_remaining_candidates
        ~on_busy:refuse
      @@ fun () ->
      (* Native continuation already owns its input in the checkpoint. Official
         clients still need the explicit goal, including any media blocks. *)
      let goal_blocks =
        match continue_from_checkpoint, runtime.Runtime_instance.execution with
        | true, Runtime_execution.Agent_core _ -> None
        | (true, (Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _ | Runtime_execution.Acp _))
        | (false, _) -> goal_blocks
      in
      (* Current-goal image identities remain eligible for an eager reading
         after selection. Other history images stay store-only; a native
         continuation resumes without admitting an eager current goal. *)
      let eager_request_images = match native_runtime, goal_blocks with
        | None, Some blocks -> blocks
        | None, None | Some _, (Some _ | None) -> [] in
      (* Official clients admit their own view at entry. An API attempt
         must first learn whether it will send the full turn at all. *)
      let admit_input () =
        match native_runtime with
        | Some _ ->
          Keeper_turn_media.canonical ~goal_blocks ~initial_messages ~agent_core_checkpoint
        | None -> Keeper_turn_media.admit
          ~input_source
          ~project_media:(Keeper_media_reading.project media_projector)
          ~media_store
          ~project_images
          ~keeper_name
          ~emit_runtime_manifest
          ~goal_blocks
          ~goal_metadata
          ~initial_messages
          ~agent_core_checkpoint
          ~runtime_id:attempt_runtime_id
          runtime
      in
      Schema_observation.with_attempt
        ~routing_run_id ~lane_attempt_index:idx ~runtime_id:attempt_runtime_id
      @@ fun () ->
      Option.iter
        (fun observe ->
           observe
             { routing_run_id
             ; runtime_id = attempt_runtime_id
             ; lane_attempt_index = idx
             ; checkpoint_owner =
                 Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution
             ; supports_request_only_context =
                 Runtime_execution.supports_request_only_context runtime.Runtime_instance.execution
             ; retains_outside_in_history =
                 Runtime_execution.retains_outside_in_history runtime.Runtime_instance.execution
             ; tool_result_inline_ceiling_bytes =
                 Runtime_execution.tool_result_inline_ceiling_bytes runtime.Runtime_instance.execution
             ; tool_surface_enabled = Keeper_attempt_admission.tools_enabled runtime
             ; usage_report = Runtime_execution.usage_report runtime.Runtime_instance.execution
             })
        on_runtime_attempt;
      let asks_model (runtime : Runtime_instance.t) =
        Option.iter (fun note -> note (Runtime_execution.model_id runtime.execution)) on_model
      in
      asks_model runtime;
      let run_official run =
        let input = admit_input () in
        let argument_source =
          Keeper_official_client_host.create_argument_source
            ~base_path ~keeper_name ~seed:argument_demotion_seed
            ~replay_prefix:input.attempt_replay_prefix_projection
            ~turn_start:(Keeper_turn_reads.official_client_boundary reads)
        in
        Log.Keeper.info ~keeper_name
          "model input references runtime=%s context_owner=official_client argument_source_available=%b"
          attempt_runtime_id
          (Option.is_some argument_source);
        let finished : Keeper_official_client_candidate.finished =
          run official_turn
            { Keeper_official_client_candidate.runtime
            ; routing_run_id
            ; lane_attempt_index = idx
            ; has_remaining_candidates = ahead.has_remaining_candidates
            ; accepts_image_input = surface.accepts_image_input
            ; tools = surface.tools
            ; loading_plan = surface.loading_plan
            ; hooks = hooks_for None
            ; goal_blocks = input.attempt_goal_blocks
            ; initial_messages = input.attempt_initial_messages
            ; argument_source
            ; holds_agent_core_checkpoint = Option.is_some input.attempt_agent_core_checkpoint
            ; on_event = attempt_on_event
            ; effect_cell
            }
        in
        { result =
            selected_runtime_result ?official_client_settlement:finished.settled_session runtime
              ~lane_attempt_index:idx finished.result
        ; checkpoint_after = None
        ; effect_disposition = finished.effect_disposition
        ; contact = Keeper_attempt_dispatch.of_turn finished.dispatch
        ; composed = Keeper_composed_request.Not_composed
        ; returned_at = Some finished.returned_at
        ; quota_reset_at = finished.quota_reset_at
        }
      in
      let run_agent_core sealed =
        let finished : Keeper_agent_core_candidate.finished =
          Keeper_agent_core_candidate.run sealed agent_core_turn
            { Keeper_agent_core_candidate.runtime
            ; lane_attempt_index = idx
            ; has_remaining_candidates = ahead.has_remaining_candidates
            ; surface
            ; hooks = hooks_for agent_core_turn.request.approval_gate
            ; admit_input
            ; eager_images = eager_request_images
            ; project_images
            ; request_runtime_id = active_id
            ; on_retry_runtime = (fun next -> asks_model next; on_retry_runtime next)
            ; on_request_evidence
            ; on_event = attempt_on_event
            ; effect_cell
            }
        in
        { result =
            selected_runtime_result finished.answered_by ~lane_attempt_index:idx finished.result
        ; checkpoint_after = finished.checkpoint_after
        ; effect_disposition = finished.effect_disposition
        ; contact = finished.contact
        ; composed = finished.composed
        ; returned_at = finished.returned_at
        ; quota_reset_at = None
        }
      in
      let finished =
        match runtime.Runtime_instance.execution with
        | Runtime_execution.Codex_app_server config ->
          run_official (Keeper_official_client_candidate.run_codex config)
        | Runtime_execution.Acp config ->
          run_official (Keeper_official_client_candidate.run_acp config)
        | Runtime_execution.Claude_code config ->
          run_official (Keeper_official_client_candidate.run_claude_code config)
        | Runtime_execution.Agent_core sealed -> run_agent_core sealed
      in
      Option.iter (fun observe -> observe finished.effect_disposition) on_attempt_effect;
      finished)
  in
  Keeper_lane_walk.run
    { lane_id = assignment_id
    ; walk_owner
    ; standing =
        { runtime_id_of =
            (function
              | Keeper_lane_walk.Resolved_runtime runtime -> runtime.Runtime_instance.id
              | Keeper_lane_walk.Missing_runtime runtime_id -> runtime_id)
        ; quota_scope_of =
            (function
              | Keeper_lane_walk.Resolved_runtime runtime ->
                Some (Runtime_instance.quota_scope_of_runtime runtime)
              | Keeper_lane_walk.Missing_runtime _ -> None)
        ; backpressure_of =
            (function
              | Keeper_lane_walk.Resolved_runtime runtime ->
                Some runtime.Runtime_instance.candidate_backpressure
              | Keeper_lane_walk.Missing_runtime _ -> None)
        ; dispatchable =
            (function
              | Keeper_lane_walk.Resolved_runtime _ -> true
              | Keeper_lane_walk.Missing_runtime _ -> false)
        ; member_of =
            (function
              | Keeper_lane_walk.Resolved_runtime runtime ->
                candidates.member_of runtime.Runtime_instance.id
              | Keeper_lane_walk.Missing_runtime runtime_id -> candidates.member_of runtime_id)
        }
    ; read_usage_after_account_refusal =
        (function
          | Keeper_lane_walk.Resolved_runtime runtime ->
            Keeper_lane_walk.read_runtime_usage_after_account_refusal runtime
          | Keeper_lane_walk.Missing_runtime _ -> ())
    ; run_attempt
    ; provider_answered =
        (fun (named : named_run_result) -> run_result_answered named.run_result)
    ; pre_tool_reject_count = (fun () -> List.length !pre_tool_rejects)
    ; attempt_continuation =
        Option.value attempt_continuation ~default:(fun ~dispatch:_ _ ->
          Runtime_attempt_dispatch.Next_may_dispatch)
    ; allow_retry =
        (fun ~runtime_id:attempt_runtime_id ~attempt error ->
          let allowed = Keeper_checkpoint_progress.same_run_retry_allowed checkpoint_progress in
          if not allowed
          then
            Log.Keeper.info
              ~keeper_name:keeper_name
              "%s: runtime lane retry deferred after typed AGENT_CORE checkpoint stage \
               (runtime_id=%s attempt=%d error_kind=%s); the next keeper cycle \
               remains eligible"
              keeper_name
              attempt_runtime_id
              attempt
              Agent_core.Error.(category error |> category_label);
          allowed)
    ; tool_results_saved =
        (fun () -> Keeper_checkpoint_progress.can_resume_after_tools checkpoint_progress)
    ; retry_deferral = runtime_retry_deferral
    ; on_attempt_error =
        (fun ~runtime_id ~attempt ~dispatch ~input_dispatch error ->
           let notify dispatch observe = observe ~runtime_id ~attempt ~dispatch error in
           Option.iter (notify dispatch) on_runtime_attempt_error;
           Option.iter (notify input_dispatch) on_runtime_input_error)
    ; on_lane_terminal_error = Option.value on_runtime_lane_terminal_error ~default:ignore
    ; emit_runtime_manifest
    }
    candidates.in_order)
;;

let run_fork ~workspace ~recheck ~owner ~runtime_id ~system_prompt ~goal =
  let module Walk = Keeper_isolated_walk in
  (* Fall through a model outage, never an authority change. No later
     candidate may resurrect a snapshot refused by an earlier check. *)
  let on_checkpoint_prepared =
    Keeper_fork_runner.request_guard (fun () ->
      recheck () |> Result.map_error (fun detail ->
        Agent_core.Error.(Config (InvalidConfig {field="fork.authority";detail})))) in
  let base_path = Walk.canonical_walk_base workspace in
  let keeper_name = Walk.throwaway_keeper_name Fork (Walk.resolved_walk_base workspace) in
  Eio.Switch.run ~name:"keeper-fork" (fun sw ->
    run_named ~runtime_id ~keeper_name ~walk_owner:(Keeper_walk_owner.Fork_walk { forked_keeper = owner }) ~on_checkpoint_prepared
      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal ~input_source:Keeper_request_source.(Sessionless Fork_snapshot)
      ~system_prompt ~masc_tools:Keeper_masc_tools.No_tools ~agent_core_tools:[]
      ~required_native_posture:Runtime_native_tools.Native_none
      ~initial_messages:[] ~raw_trace:None ~sw ())
;;

type patch_walk_failure =
  { error : Agent_core.Error.t
  ; attempt_errors : Agent_core.Error.t list
  ; held : Keeper_runtime_walk_evidence.held list
  }

let run_patch_walk ~workspace ~patch_id ~walk_id ~host ~runtime_id ~system_prompt ~goal ~tools =
  let module Walk = Keeper_isolated_walk in
  (* A candidate that cannot carry the declared lookups is passed over: the
     walk never runs with them missing. *)
  let tool_requirement =
    match tools with
    | [] -> Keeper_required_tools.Optional
    | _ :: _ -> Keeper_required_tools.Required
  in
  let attempt_errors = ref [] in
  let held = ref [] in
  let base_path = Walk.canonical_walk_base workspace in
  let keeper_name = Walk.throwaway_keeper_name Patch (Walk.resolved_walk_base workspace) in
  Eio.Switch.run ~name:"patch-walk" (fun sw ->
    run_named ~runtime_id ~keeper_name ~walk_owner:(Keeper_walk_owner.Patch_walk { patch_id; walk_id; host })
      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal ~input_source:Keeper_request_source.(Sessionless Patch_walk)
      ~system_prompt ~cache_system_prompt:true ~tools ~agent_core_tools:tools ~tool_requirement
      (* An official client refuses tools that come without a context
         ([Keeper_official_client_host.dynamic_tools]). The walk's own is
         empty: it shares nothing with its host Keeper. *)
      ~context:(Agent_core.Context.create ())
      ~required_native_posture:Runtime_native_tools.Native_none
      ~on_runtime_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ error ->
        attempt_errors := error :: !attempt_errors)
      ~on_runtime_lane_terminal_error:(fun (terminal : Keeper_lane_walk.lane_terminal_error) -> held := terminal.Keeper_lane_walk.held)
      ~initial_messages:[] ~raw_trace:None ~sw ())
  |> Result.map_error (fun error ->
    { error; attempt_errors = List.rev !attempt_errors; held = !held })
;;

module For_testing = struct
  let model_retry_same_account = Keeper_lane_walk.model_retry_same_account
  let walk_input_pairing = Keeper_walk_owner.walk_input_pairing
  let patch_walk_owner ~patch_id ~walk_id ~host = Keeper_walk_owner.Patch_walk { patch_id; walk_id; host }
  let model_retry_same_endpoint = Keeper_lane_walk.model_retry_same_endpoint
  let model_retry_candidate_admitted = Keeper_lane_walk.model_retry_candidate_admitted

  let run_result_answered = run_result_answered

  let make_deferred_runtime_lane ~assignment_id ~failed_runtime_id
        ~next_runtime_id ~later_runtime_ids ~failure =
    Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id ~failed_runtime_id
      ~next_runtime_id ~later_runtime_ids ~failure
  ;;

  let resumed_member = Keeper_walk_order.resumed_member

  let checkpoint_after_attempt = checkpoint_after_attempt
  let apply_accept = Keeper_turn_driver_try_provider.For_testing.apply_accept
  let modality_reroute_candidates = Keeper_modality_reroute.modality_reroute_candidates
  let attempt_runtimes_for_turn = Keeper_modality_reroute.attempt_runtimes_for_turn
  let lane_modality_reroute_decision = Keeper_modality_reroute.lane_modality_reroute_decision
  let dedupe_runtimes_preserve_order = Keeper_modality_reroute.dedupe_runtimes_preserve_order
  let resolve_runtime_candidates = Keeper_lane_walk.resolve_runtime_candidates
  let resolve_runtime_candidate_for_attempt =
    Keeper_lane_walk.resolve_runtime_candidate_for_attempt

  let selected_runtime_result = selected_runtime_result
  let accept_no_progress_should_try_next =
    Keeper_turn_driver_try_runtime.accept_no_progress_should_try_next
end
