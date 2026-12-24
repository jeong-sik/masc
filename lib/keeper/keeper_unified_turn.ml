(** MASC orchestration of a Keeper turn.

    Observes current state, prepares the turn prompt and calls
    [Keeper_agent_run.run_turn] through [Keeper_unified_turn_execution].
    [Keeper_turn_driver] dispatches each runtime attempt to AGENT_CORE or an
    official client according to [Runtime_execution.t].

    Error classification predicates are in [Keeper_error_classify]. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile
open Keeper_context_runtime
include Keeper_turn_helpers
include Keeper_turn_runtime_budget
include Keeper_unified_turn_types

type source_disposition =
  | Follow_failure_route
  | Response_releases_at of float

type turn_failure =
  { error : Agent_core.Error.t
  ; runtime_id : string
  ; route : Keeper_runtime_failure_route.route
  ; source_disposition : source_disposition
  ; deferred_runtime_lane : Keeper_turn_driver.deferred_runtime_lane option
  }

exception Owner_meta_commit_failed of string

(* A commit that fails leaves the Keeper's durable state behind the turn it
   just ran; the cycle stops here rather than run on from it. *)
let commit_turn_with_attempt_spend
      ~config
      ~keeper_turn_id
      ~before
      ~attempt_spend
      ~settled_start
      after
  =
  match
    Keeper_turn_spend_commit.commit
      ~config ~keeper_turn_id ~before ~attempt_spend ~settled_start after
  with
  | Ok committed -> committed
  | Error error ->
    raise (Owner_meta_commit_failed (Keeper_turn_spend_commit.error_to_string error))
;;

let turn_failure_of_error
      ~runtime_id
      ~fallback_boundary
      ~exact_failure_execution
      ~deferred_runtime_lane
      error
  =
  match exact_failure_execution with
  | Some (runtime_id, route, source_disposition) ->
    { error; runtime_id; route; source_disposition; deferred_runtime_lane }
  | None ->
    { error
    ; runtime_id
    ; route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:fallback_boundary
          error
    ; source_disposition = Follow_failure_route
    ; deferred_runtime_lane
    }
;;

type turn_success =
  | Turn_completed of { meta : keeper_meta }
  | Turn_checkpointed of { meta : keeper_meta }
  | Turn_rolled_over of { meta : keeper_meta }
  | Turn_input_required of keeper_meta
  | Turn_cancelled of keeper_meta
  | Turn_skipped of keeper_meta
  | Turn_rested of
      { meta : keeper_meta
      ; rest : Keeper_turn_driver.provider_rest
      ; deferred_runtime_lane : Keeper_turn_driver.deferred_runtime_lane option
      }

let completed_outcome success : Keeper_transition_audit.completed_turn_outcome option =
  match success with
  | Turn_completed _ -> Some Turn_substantive
  | Turn_checkpointed _ | Turn_rolled_over _ | Turn_input_required _ -> Some Turn_deferred
  | Turn_rested _ -> Some Keeper_transition_audit.Turn_rested
  | Turn_cancelled _ | Turn_skipped _ -> None
;;

let turn_success_of_stop_reason ~meta = function
  | Runtime_agent.Completed _ -> Turn_completed { meta }
  | Runtime_agent.Yielded_to_durable_stimulus _ ->
    Turn_checkpointed { meta }
  | Runtime_agent.Rolled_over _ -> Turn_rolled_over { meta }
  | Runtime_agent.InputRequired _ -> Turn_input_required meta
;;

(* Intake admits a whole conversation backlog as one wake: it batches
   one connector conversation's pending rows together with every other ready
   payload, including a compatible HITL cohort, so a batch is not connector rows
   only. The batch continues on one channel only when every member has a routable
   channel and all of them are the same conversation; one channel-less member
   ([Board_signal], [Bootstrap], ...) routes the batch nowhere. The chosen
   member is the last in the wake's order, which is intake's selection order
   over the queue's urgency-stable order rather than arrival order. All Slack
   members already agree on the workspace, channel, DM binding and thread
   root, but not on who wrote. A post in the conversation reaches every one of
   them, so a member whose writer the Keeper's own posts may not reach is
   chosen over the last one. *)
let wake_conversation = function
  | Keeper_registry.Woken (_ :: _ as payloads) ->
    let routable payload =
      match Keeper_event_queue.continuation_channel_of_payload payload with
      | Some channel when Keeper_continuation_channel.is_routable channel ->
        Some channel
      | Some _ | None -> None
    in
    let members = List.rev_map routable payloads in
    (match members with
     | Some newest :: older
       when List.for_all
              (function
                | Some channel ->
                  Keeper_continuation_channel.same_conversation channel newest
                | None -> false)
              older ->
       Some (newest, members)
     | Some _ :: _ | None :: _ | [] -> None)
  | Keeper_registry.Woken []
  | Keeper_registry.Proactive_tick
  | Keeper_registry.Chat_request -> None
;;

let choose_continuation ~keeper_name = function
  | None -> None
  | Some (newest, members) ->
    let takes_no_posts member =
      Result.is_error (Keeper_chat_writer.takes_posts ~keeper_name member)
    in
    (match List.find_opt takes_no_posts members with
     | Some member -> member
     | None -> Some newest)
;;

let continuation_channel_of_wake ~keeper_name wake =
  choose_continuation ~keeper_name (wake_conversation wake)
;;

(* A registered Slack conversation may wake before the app's hello. Wait once
   for the whole conversation, then read every writer with the current app.
   If verification is still pending, leave the batch for the next cycle. *)
let await_continuation_channel_of_wake ~keeper_name ~clock wake =
  let conversation = wake_conversation wake in
  let choose () = Ok (choose_continuation ~keeper_name conversation) in
  match conversation with
  | Some (Keeper_continuation_channel.Slack { registration = Some _; _ }, _) ->
    (match clock with
     | Some clock ->
       (match Slack_apps.await_verified_app ~keeper_name ~clock ~timeout_sec:None with
        | Verification_timed_out -> Error `Verification_pending
        | App_ready | App_unavailable -> choose ())
     | None ->
       if Slack_apps.verification_pending ~keeper_name then Error `Verification_pending
       else choose ())
  | None | Some ((Slack { registration = None; _ } | Dashboard _ | Discord _
                 | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _), _) ->
    choose ()
;;

let run_keeper_cycle
      ~(before_dispatch_authority : unit -> (unit, string) result)
      ~(execution_path : Keeper_unified_metrics_decision.execution_path)
      ?on_turn_started
      ?deferred_runtime_lane
      ?on_deferred_runtime_consumed
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(publication_recovery_provider :
          Keeper_publication_recovery_availability.provider)
      ~(observation : Keeper_world_observation.world_observation)
      ~(turn_input : Keeper_heartbeat_source_batch.turn_input)
      ~(turn_decision : Keeper_world_observation.keeper_cycle_decision)
      ?shared_context
      ?event_bus
      ?hitl_resolutions
      ()
  : (turn_success, turn_failure) result
  =
  let wake = Keeper_heartbeat_source_batch.wake turn_input in
  match await_continuation_channel_of_wake ~keeper_name:meta.name
          ~clock:(Eio_context.get_clock_opt ()) wake with
  | Error `Verification_pending ->
    Keeper_heartbeat_source_batch.verification_pending turn_input;
    Ok (Turn_skipped meta)
  | Ok continuation_channel ->
  match
    Keeper_publication_recovery_scope.resolve_turn_resources
      ~provider:publication_recovery_provider
      ~base_path:config.base_path
      ~keeper_name:meta.name
  with
  | Error failure ->
    let error =
      Agent_core.Error.Config
        (Agent_core.Error.InvalidConfig
           { field = "keeper.publication_recovery_scope"
           ; detail =
               Keeper_publication_recovery_scope.failure_to_string failure
           })
    in
    Error
      { error
      ; runtime_id = Keeper_meta_contract.runtime_id_of_meta meta
      ; route =
          Keeper_runtime_failure_route.route_of_error
            ~boundary:Keeper_runtime_failure_route.Masc_execution
            error
      ; source_disposition = Follow_failure_route
      ; deferred_runtime_lane = None
      }
  | Ok { entry; publication_recovery } ->
  match
    Keeper_unified_turn_pre_dispatch.turn_profile_and_meta
      ~base_path:config.base_path
      ~entry_meta:entry.meta
  with
  | Error error ->
    Error
      { error
      ; runtime_id = Keeper_meta_contract.runtime_id_of_meta meta
      ; route =
          Keeper_runtime_failure_route.route_of_error
            ~boundary:Keeper_runtime_failure_route.Masc_execution
            error
      ; source_disposition = Follow_failure_route
      ; deferred_runtime_lane = None
      }
  | Ok (entry_profile_defaults, meta) ->
  let lane =
    match execution_path with
    | Keeper_unified_metrics_decision.Direct_turn -> Keeper_execution_outcome.Direct
    | Autonomous_cycle -> Keeper_execution_outcome.Autonomous turn_decision
  in
  let channel = turn_decision.channel in
  (* 0. Phase gate + state-aware runtime routing.
     The gate owns turn executability. *)
  let registry_base_path = config.base_path in
  let exact_failure_execution = ref None in
  (* Quota expiry is wall-clock provider evidence. Freeze this observation so
     shaping and dispatch share one resumed walk. NDT-OK. *)
  let quota_snapshot_now = Unix.gettimeofday () in
  let deferred_runtime_lane =
    Option.map
      (Keeper_turn_driver.resumed_runtime_lane
         ~keeper_name:meta.name
         ~spill:(Runtime.spill_of_keeper ~keeper_name:meta.name)
         ~now:quota_snapshot_now)
      deferred_runtime_lane
  in
  (* Take the turn number at function entry so phase-gate and runtime-routing
     terminal paths can include it in the receipt and observability stream.
     The Owner has spent it before anything below writes under it (#52839). *)
  match Keeper_turn_allocation.allocate ~config ~keeper_name:meta.name with
  | Error allocation_error ->
    let error =
      Keeper_turn_allocation.to_core_error
        ~config
        ~keeper_name:meta.name
        allocation_error
    in
    Error
      { error
      ; runtime_id = Keeper_meta_contract.runtime_id_of_meta meta
      ; route =
          Keeper_runtime_failure_route.route_of_error
            ~boundary:Keeper_runtime_failure_route.Masc_execution
            error
      ; source_disposition = Follow_failure_route
      ; deferred_runtime_lane = None
      }
  | Ok keeper_turn_id ->
  let runtime_manifest_context : Keeper_runtime_manifest.turn_context =
    { manifest_keeper_name = meta.name
    ; manifest_trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id
    ; manifest_keeper_turn_id = Some keeper_turn_id
    }
  in
  let turn_start = Mtime_clock.now () in
  let initial_turn_state : Keeper_unified_turn_types.turn_state =
    { manifest_seq = 0
    ; last_execution = None
    ; degraded_retry_settled = None
    ; deferred_runtime_lane = None
    ; failure_reason = None
    ; runtime_attempt_errors = []
    ; lane_terminal_error = None
    }
  in
  let turn_state =
    Keeper_unified_turn_manifest.append_manifest
      ~config
      ~runtime_manifest_context
      ~turn_start
      ~turn_state:initial_turn_state
      ~site:"turn_started"
      ~decision:
        (`Assoc
          [
            ( "channel",
              `String (Keeper_world_observation.channel_to_string channel) );
            ( "intake_sources",
              Keeper_heartbeat_source_batch.observed_sources_to_yojson
                (Keeper_heartbeat_source_batch.sources turn_input) );
          ])
      Keeper_runtime_manifest.Turn_started
  in
  Keeper_turn_fsm.emit_transition
    ~keeper_name:meta.name
    ~turn_id:keeper_turn_id
    ~prev:Keeper_turn_fsm.Idle
    Keeper_turn_fsm.Phase_gating;
  (* SupervisorRequestsStop / HonorStopSignal — check stop signal at turn entry.
     If the supervisor set [fiber_stop] between the [should_run_turn] gate in the
     heartbeat loop and this point, honor it cooperatively before any I/O is issued.
     Satisfies the FSM contract: active state observed → SupervisorRequestsStop
     (Phase_gating → Phase_gating, stop signal acknowledged) then HonorStopSignal
     (Phase_gating → Cancelled supervisor_stop). *)
  (* Phase gate stage extracted to
     [Keeper_unified_turn_phase_gate].  The main turn body is wrapped
     as a nested [main_path] function so the caller can match on a
     typed [phase_gate_outcome] and dispatch each terminal outcome at
     the top of the function body, rather than burying early-exits in
     deeply nested match arms.

     State-aware runtime routing resumes inside [main_path]. *)
  let observation_token = Keeper_turn_observation_token.fresh () in
  (* The turn's ref once its first request was built: the id its [Turn_closed]
     patchbay event takes. [build_turn_prompt] sets it. *)
  let first_request_turn = ref None in
  let finish_observation outcome =
    (* The final turn result owns the audit. The registry's token check also
       makes cleanup safe when the main path raised before installing it. *)
    (try
       Eio.Cancel.protect (fun () ->
         Keeper_registry.mark_turn_finished
           ?outcome ~observation_token ~base_path:config.base_path meta.name)
     with
     | e -> (* cancel-guard-ok: the file write is protected from ambient cancellation. *)
       Log.Keeper.warn
         ~keeper_name:meta.name
         "%s: mark_turn_finished in turn cleanup raised: %s"
         meta.name
         (Printexc.to_string e);
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string TurnCleanupFailures)
         ~labels:[ "keeper", meta.name; "site", Keeper_turn_cleanup_failure_site.(to_label Mark_turn_finished) ]
         ());
    (* The rows this turn carried are still in the queue here. The heartbeat
       settles them and then lets the patchbay look at the group
       ([Patchbay_runtime.on_keeper_rows_settled]). *)
    Patchbay_runtime.on_keeper_turn_closed ~config ~keeper_name:meta.name
      ~turn:!first_request_turn
  in
  let main_path (turn_state : Keeper_unified_turn_execution.turn_state)
    : ((turn_success, Agent_core.Error.t) result
       * Keeper_unified_turn_execution.turn_state) Keeper_turn_span.t
    =
      let effective_runtime_id =
        match deferred_runtime_lane with
        | Some hint -> Keeper_turn_driver.resumed_head hint
        | None -> Keeper_meta_contract.runtime_id_of_meta meta
      in
      let source =
        match Runtime.runtime_id_for_keeper meta.name with
        | Some id when String.trim id <> "" -> "assigned"
        | Some _ | None ->
          (match Runtime_account_access.engine_keeper_admission meta.name with
           | Runtime_account_access.Registered_operator_keeper -> "default"
           | Runtime_account_access.Active_person_keeper _
           | Runtime_account_access.Owner_disabled _
           | Runtime_account_access.Unregistered_keeper
           | Runtime_account_access.Authz_uncertain -> "unassigned")
      in
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string RuntimeSelected)
        ~labels:[("keeper", meta.name); ("runtime_id", effective_runtime_id); ("source", source)]
        ();
      let turn_state =
        Keeper_unified_turn_manifest.append_manifest
          ~config
          ~runtime_manifest_context
          ~turn_start
          ~turn_state
          ~site:"runtime_routed"
          ~runtime_id:effective_runtime_id
          (* Internal observability — manifest decision reason label, not a redacted public surface *)
          ~decision:(`Assoc [ "reason", `String "runtime" ])
          Keeper_runtime_manifest.Runtime_routed
      in
      (* Concrete runtime health/capacity is owned by AGENT_CORE/provider
         adapters; routing here does not consult it. *)
      (
         (* pre-dispatch validation extracted to
            [Keeper_unified_turn_pre_dispatch].  profile_defaults stays
            in scope so the retry-loop block below can also call the
            extracted builder with the same defaults. *)
         let effective_runtime_runtime_name = effective_runtime_id in
         (* The snapshot is the one already overlaid onto [meta] above. Loading
            it a second time here is what let the two halves disagree: the
            reload fed the runtime builder while [meta] stayed un-overlaid. *)
         (* The User message's writers go on the session record once the turn
            has its runtime and before anything runs, as a chat turn's input
            writers do. A turn whose writers cannot go on it does not run. *)
         let profile_and_execution =
           match
             Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta
               ~runtime_id:effective_runtime_runtime_name
               ~deferred_runtime_lane
           with
           | Error err -> Error err
           | Ok execution ->
             (* The heartbeat gives every cycle a batch of settled approvals;
                an empty one resumes nothing. *)
             let settled =
               Option.fold ~none:[] ~some:Keeper_hitl_resolution_batch.resolutions hitl_resolutions
             in
             let record_writers =
               match deferred_runtime_lane, settled with
               | None, [] -> Keeper_tool_entry.record_turn_writers ~keeper_turn_id
               | Some _, _ | None, _ :: _ -> Keeper_tool_entry.record_continuation_writers
             in
             (* Text this Keeper's own model wrote in an earlier turn. A
                settled approval brings back the call it was asked for, the
                rows bring a question, a schedule's message or what a fork was
                given, and a line still owed can be a request it sent to
                itself. *)
             let made_in =
               List.map
                 (fun (resolution : Keeper_event_queue.hitl_resolution) ->
                    Keeper_approval_queue.asked_in
                      ~base_path:config.base_path ~id:resolution.approval_id)
                 settled
               @ Keeper_earlier_turns.of_events ~config ~keeper_name:meta.name
                   observation.pending_board_events
               @ Keeper_earlier_turns.of_owed_lines ~keeper_name:meta.name
                   observation.pending_messages
             in
             (* The lines still owed an answer ride the turn's context, and
                each row names who wrote it. *)
             record_writers ~config ~meta ~made_in
               (Keeper_unified_prompt.autonomous_user_message_writers observation
                @ Keeper_world_observation_message_scope.pending_writers
                    observation.pending_messages)
             |> Result.map (fun () -> entry_profile_defaults, execution)
         in
         (match profile_and_execution
          with
          | Error err ->
            Option.iter
              (fun _ ->
                 Option.iter
                   (fun consume -> consume ())
                   on_deferred_runtime_consumed)
              deferred_runtime_lane;
            (* The receipt carries the error itself.
               [record_pre_dispatch_terminal_observation] records in four
               typed fields that the turn never dispatched:
               [completion_contract_result = Completion_not_dispatched],
               [runtime_outcome = Runtime_not_dispatched],
               [runtime_attempt_count = 0] and [runtime_lane_attempt_count = 0]. *)
            let terminal_reason = Keeper_terminal_reason.Failed err in
            let error_message = Agent_core.Error.to_string err in
            Log.Keeper.error
              ~keeper_name:meta.name
              "%s: pre_dispatch failed: %s"
              meta.name
              error_message;
            (* The same discarded classification as the Streaming path below:
               both arms were wildcards and the branch was decided by the
               [when] guard, which never looks at the scrutinee. Written as
               the two-way choice it is. Whether a masc-internal failure
               deserves a reason of its own is #33671. *)
            let failure_reason =
              if EC.is_runtime_exhausted_error err
              then
                Keeper_turn_fsm.Failure_runtime_unavailable
                  { base = effective_runtime_runtime_name; resolved = None }
              else
                Keeper_turn_fsm.Failure_provider_error
                  { kind = Agent_core.Error.(category err |> category_label)
                  ; detail = error_message
                  }
            in
            Keeper_turn_fsm.emit_transition
              ~keeper_name:meta.name
              ~turn_id:keeper_turn_id
              ~prev:Keeper_turn_fsm.Runtime_routing
              (Keeper_turn_fsm.Failed failure_reason);
            record_pre_dispatch_terminal_observation
              ~config
              ~meta
              ~runtime_id:effective_runtime_runtime_name
              ~outcome:`Error
              ~terminal_reason
              ~trajectory_outcome:
                (Trajectory.Failed (Keeper_terminal_reason.to_wire terminal_reason))
              ~error_kind:
                (Keeper_execution_receipt.error_kind_of_string
                   Agent_core.Error.(category err |> category_label))
              ~error_message
              ~keeper_turn_id
              ();
            Keeper_turn_span.before_dispatch (Error err, turn_state)
          | Ok (profile_defaults, initial_execution) ->
            let turn_state =
              Keeper_unified_turn_manifest.append_manifest
                ~config
                ~runtime_manifest_context
                ~turn_start
                ~turn_state
                ~site:"runtime_execution_built"
                ~runtime_id:effective_runtime_runtime_name
                ~decision:
                  (`Assoc
                    [ "runtime_execution_built", `Bool true
                    ; "routing_action", `String "runtime_execution_built"
                    ; "routing_reason", `String "pre_dispatch_success"
                    ])
                Keeper_runtime_manifest.Runtime_execution_built
            in
            Keeper_event_publisher.publish_runtime_execution_built
              ~keeper_name:meta.name
              ~runtime_id:initial_execution.runtime_id
              ~max_context:initial_execution.max_context
              ~effective_budget:initial_execution.max_context_resolution.effective_budget
              ~temperature:initial_execution.temperature;
            let turn_id = keeper_turn_id in
            let (_ : Keeper_turn_attempt_observer.start_observation) =
              Keeper_turn_attempt_observer.record_turn_start
                ~base_path:registry_base_path
                ~keeper:meta.name
                ~turn_id
            in
               Keeper_turn_fsm.emit_transition
                 ~keeper_name:meta.name
                 ~turn_id:keeper_turn_id
                 ~prev:Keeper_turn_fsm.Runtime_routing
                 Keeper_turn_fsm.Awaiting_provider;
               (* Yield before CPU-bound prompt construction so the Eio scheduler
         can service HTTP handlers between keeper turn setups. *)
               Eio.Fiber.yield ();
               (* 2. Build unified prompt — diversity entropy recorded in decision_audit
         (keeper_keepalive.ml), not injected into prompt (#6814). *)
               (* Resolve the claimed task and goal titles here (the
                  turn runner owns config), so the prompt can render what the
                  keeper holds and why it woke. Task absence, a dangling id,
                  and an unavailable backlog remain distinct typed prompt
                  inputs; observation failure must not crash the turn or imply
                  that the keeper holds no task. *)
               let preparation_turn_ref = Ids.Turn_ref.make
                 ~trace_id:runtime_manifest_context.manifest_trace_id ~absolute_turn:keeper_turn_id in
               let preview = Keeper_turn_preview.reset ~base_path:config.base_path ~keeper_name:meta.name ~execution_scope:None
                 ~turn_ref:(Some preparation_turn_ref)
                 ~now:(Time_compat.now ())
                 ~redaction:(Keeper_secret_redaction.snapshot ~base_path:config.base_path
                   ~keeper_name:meta.name) in
               let start_reasons =
                 match turn_decision.verdict with
                 | Keeper_world_observation.Run { reasons = first, rest } ->
                     List.map Keeper_world_observation_turn_types.turn_reason_to_string
                       (first :: rest)
                 | Keeper_world_observation.Skip _ -> []
               in
               Keeper_turn_preview.note_work_context ~writer:preview
                 { task_id = Keeper_runtime_contract.current_task_id_opt meta; start_reasons };
               Keeper_preparation_runtime_observation.with_turn ~config
                 ~keeper_name:meta.name ~preview @@ fun () ->
               let current_task,skill_snapshot =
                 Keeper_turn_preview.with_preparation ~writer:(Some preview)
                   ~turn_ref:(Some preparation_turn_ref) ~phase:Keeper_turn_preview.Task_preparation (fun () ->
               let current_task =
                 Keeper_world_observation_inputs.read_current_task ~config ~meta
               in
               let skill_snapshot =
                 Keeper_agent_run.capture_skill_snapshot
                   ~base_path:config.base_path
               in
               current_task,skill_snapshot)
               in
               let tool_authority =
                 Keeper_skill_preparation_runtime_observation.with_turn
                   ~preview
                   ~config ~keeper_name:meta.name
                   ~turn_ref:preparation_turn_ref
                   ~phase:Keeper_skill_preparation_runtime_observation.Autonomous_turn_capture @@ fun () ->
                 Keeper_turn_tool_authority.capture_for_wake ~wake
                   ~config ~keeper_name:meta.name ~snapshot:skill_snapshot
               in
               let active_goal_summaries =
                 Keeper_unified_prompt.active_goal_summaries ~config ~keeper_name:meta.name
               in
               let {Keeper_turn_shared_inputs.lane_updates;workspace_memory;wiki_contents;shared_storage} =
                 Keeper_turn_shared_inputs.observe ~preview ~config
                   ~keeper_name:meta.name ?keeper_uid:meta.keeper_id () in
               let recent_work = Keeper_recent_work.collect ~config ~meta in
               let scheduled_wake_prior_attempts =
                 Keeper_unified_prompt.scheduled_wake_prior_attempts
                   ~base_path:config.base_path
                   ~keeper_name:meta.name
                   ~not_before:(Time_compat.now ())
                   observation.pending_board_events
               in
               (* Whether this turn takes up one that rolled over at the input
                  limit: the turn log's last unit says so, before and after
                  this turn's admission alike (RFC
                  turn-rolls-over-when-one-turn-overflows-the-window, D4). A
                  log this process cannot read says no. *)
               let continuation =
                 match
                   Keeper_turn_log_store.read_tail_and_unit_end
                     (Keeper_turn_log_store.path_for_keepers_dir
                        ~keepers_dir:(Workspace.keepers_runtime_dir config)
                        ~keeper_id:meta.name)
                 with
                 | Ok (tail, unit_end) ->
                   Keeper_turn_log_store.continuation
                     ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                     tail unit_end
                 | Error (_ : Keeper_turn_log_store.read_error) ->
                   Keeper_turn_log_store.No_rolled_over_turn
               in
               let render_prompt,prompt_parts =
                 Keeper_turn_preview.with_preparation ~writer:(Some preview)
                   ~turn_ref:(Some preparation_turn_ref) ~phase:Keeper_turn_preview.Prompt_preparation (fun () ->
                 Eio_guard.with_named_switch "turn:prompt" (fun () ->
                 let prepared = Keeper_unified_prompt.prepare_prompt
                     ~turn_decision
                     ~origin_channel:
                       (Option.map
                          (Keeper_wake_reply_delivery.origin ~keeper_name:meta.name)
                          continuation_channel)
                     ~current_task
                     ~active_goal_summaries
                     ~workspace_memory
                     ~wiki_contents
                     ~shared_storage
                     ~lane_updates
                     ~scheduled_wake_prior_attempts
                     ~continuation
                     ~observation
                     () in
                 let render_prompt ?workspace_memory_access own_recent_actions tools =
                   let recent_work = Keeper_recent_work.transmit ~base_path:config.base_path ~tools recent_work in
                   Keeper_unified_prompt.project_prompt prepared ?workspace_memory_access
                     ~own_recent_actions ~recent_work () in
                 render_prompt,render_prompt observation.own_recent_actions []))
               in
               let { Keeper_unified_prompt.world_state; user_message; _ } = prompt_parts in
               let dynamic_context_for_tools = Some (fun access ->
                 let tools = Keeper_request_tool_access.offered access in
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   let own_recent_actions =
                     Result.map
                       (Keeper_own_recent_actions.externalize_failures
                          ~base_path:config.base_path ~keeper_name:meta.name ~tools)
                       observation.own_recent_actions in
                   let world =
                     (render_prompt ~workspace_memory_access:access own_recent_actions tools).world_partition
                   in
                   match Keeper_request_tool_access.supports_request_only_context access,
                         turn_decision.channel, continuation_channel with
                   | true, Keeper_world_observation.Reactive, Some route
                     when Env_config_keeper.KeeperMemoryOs.recall_enabled () ->
                     (match Keeper_connector_memory_recall.for_turn ~base_path:config.base_path
                              ~keeper_id:meta.name ~batch:(Keeper_heartbeat_source_batch.sources turn_input)
                              ~route with
                      | Ok (Some text) ->
                        Keeper_context_layers.append_unattributed world Connector_personal_memory text
                      | Ok None -> world
                      | Error _ ->
                        Log.Keeper.warn ~keeper_name:meta.name "Scoped connector memory read was unavailable";
                        world)
                   | (true | false), (Reactive | Scheduled_autonomous), _ -> world)) in
               Eio.Fiber.yield ();
               let base_dir = session_base_dir config in
               (* Ensure session dir tree for trace artifacts. *)
               let (_ : string) =
                 Keeper_fs.ensure_dir
                   (Filename.concat
                      base_dir
                      (Keeper_id.Trace_id.to_string meta.runtime.trace_id))
               in
               let trajectory_acc = create_trajectory_acc ~config ~meta in
               (* One carrier per cycle. The pre-request hook
                  writes the effective turn policy here; the decision records
                  below read the same cell, so a concurrent run of this keeper
                  can never substitute its own identity. *)
               let turn_ctx_cell =
                 Keeper_tool_call_log.create_turn_ctx_cell ()
               in
               (* 4. Build turn prompt callback. The system prompt is the base
                  prompt [Keeper_run_context] built -- the same one a direct
                  turn sends. Rendering a second one here read the
                  constitution ledger twice per turn, and the two reads could
                  disagree (#38354). *)
               (* Per cycle, not per candidate, and that is exact: the
                  callback runs once per [Keeper_agent_run.run_turn], after
                  [prepare_run_context] and before the candidate walk
                  ([Keeper_turn_driver.run_named]), and every candidate sends
                  this one prompt. [do_run] calls [run_turn] once per cycle.
                  A cycle whose prepare failed never calls it, so the failure
                  log says [not_sent]. *)
               let sent_system_prompt_bytes = ref None in
               let build_turn_prompt ~base_system_prompt ~messages:_
                 : Keeper_agent_run.turn_prompt
                 =
                 sent_system_prompt_bytes := Some (String.length base_system_prompt);
                 (* Request metrics are emitted by the pre-request hook after
                    the offered tool surface selects the transmitted context. *)
                 (* The observation frame rides [dynamic_context]: rebuilt fresh
                    every turn and composed into the per-turn system prompt, so
                    it never enters the persisted AGENT_CORE conversation. Persisting
                    it as a user message re-fed the model its own observations
                    (943/945 identical frames in one live checkpoint, #25193)
                    and exhausted the request window. Persisted user content is utterances
                    only (wake marker, answered Asks, and HITL resolutions). *)
                 first_request_turn := Some preparation_turn_ref;
                 { dynamic_context = world_state; dynamic_context_for_tools }
               in
               (* 5. Run via Agent_core.Agent.run() with transient-error retry.
                  The turn-local AGENT_CORE Event_bus preserves factual
                  ToolCalled/ToolCompleted pairing and drives
                  Streaming⇄Awaiting_tool_result FSM transitions. It does
                  not infer tool effects or veto retry. *)
               let turn_state =
                 { turn_state with last_execution = Some initial_execution }
               in
               let event_scope =
                 Keeper_turn_scope.create ~keeper_turn_id ~keeper_name:meta.name
               in
               let turn_event_bus_state =
                 Keeper_unified_turn_event_bus.create
                   ?event_bus
                 (* Mirror the in-flight tool count into the
                    live turn_observation so the supervisor sweep excludes
                    active tool execution from the no-progress window. *)
                   ~on_pending_count_change:(fun count ->
                     Keeper_registry.record_turn_tool_inflight
                       ~observation_token
                       ~base_path:config.base_path
                       meta.name
                       ~count)
                   ~keeper_name:meta.name
                   ~scope:event_scope
                   ()
               in
               let event_bus = Keeper_unified_turn_event_bus.publishing_bus turn_event_bus_state in
               (* PR-J: [?site] labels the call-site so metric queries can attribute
         drain pressure to background polling vs unsubscribe vs the
         retry path. [outcome=drained] when at least one event was
         pulled, [outcome=empty] otherwise (the latter is the no-op
         tick that establishes the lock-acquire baseline). *)
               let drain_turn_event_bus ?(site = "unspecified") () =
                 Keeper_unified_turn_event_bus.drain ~site turn_event_bus_state
               in
               let start_background_turn_event_bus_drain ~clock =
                 Keeper_unified_turn_event_bus.start_background_drain
                   ~clock
                   turn_event_bus_state
               in
               (* Mark turn boundary for the composite observer (issue #7122).
         [mark_turn_started] installs [current_turn_observation = Some _]
         so the composite observer can surface live in-turn states like
         [`Executing`]. The matching [mark_turn_finished] in the finally
         block clears the field, preventing stale state on idle keepers. *)
               Keeper_registry.mark_turn_started ~observation_token ~base_path:config.base_path ~wake
                 ~turn_id:keeper_turn_id meta.name;
               Option.iter (fun started -> started ()) on_turn_started;
               (* Refresh from the committed owner projection, then put the
                  TOML back on. The projection is durable keeper JSON, which
                  omits the TOML-owned fields on purpose
                  ([Keeper_meta_contract.effective_meta_result]), so adopting
                  it whole handed the rest of the turn a meta whose
                  sandbox_profile had reverted to the decoder's placeholder --
                  a keeper whose TOML said docker then ran Execute somewhere
                  else while the status API, which overlays separately, kept
                  answering docker (#31178). The host arm that made it "on the
                  host" is gone (#32078); the drift it describes is not.

                  [effective_meta_of_profile_defaults] exists for exactly this
                  second overlay: the turn loaded [entry_profile_defaults]
                  once in [turn_profile_and_meta] and reapplies it here rather
                  than re-reading the profile, so two reads inside one turn
                  cannot disagree.

                  A profile that no longer applies is not a reason to run the
                  turn under the looser sandbox, so that keeps the meta the
                  turn was admitted with -- the same thing the two arms below
                  already do. *)
               let meta =
                 match
                   Keeper_owner_registry.get
                     ~base_path:config.base_path
                     ~keeper_name:meta.name
                 with
                 | Ok owner ->
                   (match (Keeper_owner.projection owner).meta with
                    | Some latest ->
                      (match
                         Keeper_meta_contract.effective_meta_of_profile_defaults
                           entry_profile_defaults
                           latest
                       with
                       | Ok effective -> effective
                       | Error detail ->
                         Log.Keeper.warn
                           ~keeper_name:meta.name
                           "kept the admitted meta: the owner projection could \
                            not be made effective: %s"
                           detail;
                         meta)
                    | None -> meta)
                 | Error _ -> meta
               in
               Keeper_unified_turn_execution.with_turn_span
                 ~on_success:completed_outcome ~meta
                 ~runtime_id:initial_execution.runtime_id
                 ~max_context:initial_execution.max_context
                 ~channel
               @@ fun trace_link ->
               let (run_result, turn_state), latency_ms =
                 (* Unsubscribe from the runtime event bus at the end of the
                    runtime attempt. Finish the registry observation after
                    the resulting turn has settled. *)
                 let streaming = ref false in
                 let cleanup stop =
                   try Eio.Cancel.protect (fun () ->
                     Keeper_unified_turn_event_bus.unsubscribe ?stop turn_event_bus_state)
                   with
                   | e -> (* cancel-guard-ok: unsubscribe runs under Cancel.protect. *)
                     Log.Keeper.warn
                       ~keeper_name:meta.name
                       "%s: unsubscribe_event_bus in turn cleanup raised: %s"
                       meta.name
                       (Printexc.to_string e);
                     Otel_metric_store.inc_counter
                       Keeper_metrics.(to_string TurnCleanupFailures)
                       ~labels:[ "keeper", meta.name; "site", Keeper_turn_cleanup_failure_site.(to_label Unsubscribe_event_bus) ]
                       ()
                 in
                 match
                   Inference_utils.timed (fun () ->
                     match Eio_context.get_clock () with
                     | Error msg -> Error (Agent_core.Error.Internal msg), turn_state
                     | Ok clock ->
                       start_background_turn_event_bus_drain ~clock;
                       let run_result, turn_state =
                         Keeper_unified_turn_execution.run
                           ~trace_link
                           ~event_scope
                           ~observation_token
                           { base_dir
                           ; build_turn_prompt
                           ; wake
                           ; continuation_channel
                           ; approval_admission = Keeper_approval_origin.Admitted
                               (Keeper_heartbeat_source_batch.selections
                                  (Keeper_heartbeat_source_batch.sources turn_input))
                           ; woken_by =
                               Keeper_heartbeat_source_batch.stimuli
                                 (Keeper_heartbeat_source_batch.sources turn_input)
                           ; hitl_resolutions
                           ; config
                           ; drain_turn_event_bus
                           ; event_bus
                           ; keeper_turn_id
                           ; meta
                           ; preview
                           ; turn_ctx_cell
                           ; observation
                           ; profile_defaults
                           ; publication_recovery
                           ; skill_snapshot
                           ; tool_authority
                           ; shared_context
                           ; trajectory_acc
                           ; deferred_runtime_lane
                           ; on_deferred_runtime_consumed
                           }
                           ~initial_execution
                           ~turn_state
                           ~before_dispatch_authority
                           ~user_message
                           ~on_streaming:(fun () -> streaming := true)
                       in
                       run_result, turn_state
                    )
                 with
                 | ((run_result, _), _) as result ->
                   let stop =
                     match run_result with
                     | Error err when EC.is_input_required_error err ->
                       Some Keeper_turn_fsm.Input_request
                     | Ok _ | Error _ -> None
                   in
                   cleanup stop;
                   result
                 | exception e ->
                   let backtrace = Printexc.get_raw_backtrace () in
                   (* Keeper_agent_run writes the interrupted turn. A
                      pre-dispatch receipt here would contradict it. *)
                   let stop =
                     if !streaming then
                       Option.map (Keeper_turn_fsm.stop_of_interruption
                         ~stopped:(fun () -> Atomic.get entry.fiber_stop))
                         (Keeper_turn_fsm.interruption e)
                     else None
                   in
                   cleanup stop;
                   Printexc.raise_with_backtrace e backtrace
               in
               let turn_event_bus =
                 drain_turn_event_bus ~site:"turn_finalize_capture" ()
               in
               (match turn_event_bus.correlation_id with
                | Some correlation_id ->
                  Keeper_registry.set_last_correlation_id
                    ~base_path:config.base_path
                    meta.name
                    correlation_id
                | None -> ());
               let coverage =
                 Keeper_unified_turn_event_bus.coverage turn_event_bus_state in
               let pending_tool_count = coverage.pending_calls in
               let event_bus_manifest_status =
                 turn_event_bus_manifest_status ~coverage turn_event_bus
               in
               let turn_state =
                 Keeper_unified_turn_manifest.append_manifest
                   ~config
                   ~runtime_manifest_context
                   ~turn_start
                   ~turn_state
                   ~site:"event_bus_correlated"
                   ~status:event_bus_manifest_status
                   ~clock_refs:
                     (Keeper_runtime_manifest.clock_refs_for_context
                        runtime_manifest_context
                        ~event:Keeper_runtime_manifest.Event_bus_correlated
                        ?event_bus_correlation_id:turn_event_bus.correlation_id
                        ?event_bus_run_id:turn_event_bus.run_id
                        ?caused_by:turn_event_bus.caused_by ())
                   ~decision:
                     (Keeper_runtime_manifest.with_payload_role ~payload_role:Operator_evidence
                        (turn_event_bus_manifest_decision ~coverage turn_event_bus))
                   Keeper_runtime_manifest.Event_bus_correlated
               in
               (* What the turn's receipt recorded, not a second answer to the
                  same question. Absent when the turn never reached
                  [Keeper_agent_run_receipt.finalize] -- a phase-gate or
                  pre-dispatch end -- and then no lane was run or left behind
                  either. *)
               let degraded_retry_applied, degraded_retry_deferred, attempt_spend, settled_start =
                 match turn_state.degraded_retry_settled with
                 | Some (settled : Keeper_agent_run.turn_settlement) ->
                   ( settled.degraded_retry_applied
                   , settled.degraded_retry_deferred
                   , settled.spend
                   , settled.settled_start )
                 | None -> None, None, [], None
               in
               (match run_result with
                | Error err when EC.is_input_required_error err ->
                  (* InputRequired: special stop condition (not a failure).
                     Cleanup has drained tools and emitted Cancelled.
                     Surface as Ok so the
                     keeper cycle does not enter failure processing. *)
                  finalize_trajectory_acc
                    ~config
                    ~keeper_name:meta.name
                    trajectory_acc
                    (Trajectory.Gated "input_required");
                  Otel_metric_store.inc_counter
                    Keeper_metrics.(to_string Turns)
                    ~labels:[ "keeper", meta.name; "outcome", "input_required" ]
                    ();
                  (* The attempt wrote under [keeper_turn_id] and may have
                     run the provider before it asked, so the turn id is
                     spent and so is what its attempts read. *)
                  let committed =
                    commit_turn_with_attempt_spend
                      ~config
                      ~keeper_turn_id
                      ~before:meta
                      ~attempt_spend
                      ~settled_start
                      { meta with
                        updated_at = now_iso ()
                      ; runtime =
                          { meta.runtime with
                            usage =
                              { meta.runtime.usage with
                                total_turns = meta.runtime.usage.total_turns + 1
                              ; last_turn_ts = Time_compat.now ()
                              }
                          }
                      }
                  in
                  Ok (Turn_input_required committed), turn_state
                | Error err ->
                  (match
                     require_last_execution_for_finalize
                       ~keeper_name:meta.name
                       turn_state
                   with
                   | Error missing_err -> Error missing_err, turn_state
                   | Ok final_execution ->
                     finalize_trajectory_acc
                       ~config
                       ~keeper_name:meta.name
                       trajectory_acc
                       (Trajectory.Failed (Agent_core.Error.to_string err));
                  let e_str = Agent_core.Error.to_string err in
                  (* Route the failure (total over core_error). A provider's
                     dated quota refusal whose next dispatch waits is a rest,
                     not a turn failure: the turn-level records below keep
                     the refusal, and the Keeper's failure accounting is left
                     as it was. *)
                  let failure_route = Keeper_unified_turn_failure.failure_route err in
                  let failure_release_at =
                    Option.bind turn_state.lane_terminal_error
                      (fun (terminal : Keeper_turn_driver.lane_terminal_error) ->
                         terminal.failure_release_at) in
                  let provider_rest, is_seat_contention_rest =
                    match
                      Keeper_unified_turn_failure.rest_of_turn_failure
                        ?stated_paths:(Option.map
                          (fun (t : Keeper_turn_driver.lane_terminal_error) -> t.stated_paths)
                          turn_state.lane_terminal_error)
                        ?failure_release_at
                        ~keeper_name:meta.name
                        ~now:(Time_compat.now ())
                        ~assignment_id:(Keeper_meta_contract.runtime_id_of_meta meta)
                        ~route:failure_route
                        ~err
                        turn_state.deferred_runtime_lane
                    with
                    | Keeper_unified_turn_failure.Quota_rest rest -> Some rest, false
                    | Keeper_unified_turn_failure.Seat_contention_rest rest -> Some rest, true
                    | Keeper_unified_turn_failure.Not_a_rest -> None, false
                  in
                  let is_transient = EC.is_transient_network_error err in
                  (match err with
                      | Agent_core.Error.Api (Timeout _) ->
                        Otel_metric_store.inc_counter
                          Keeper_metrics.(to_string Agent_coreTimeoutClassifications)
                          ~labels:[ "classification", "transient_network" ]
                          ()
                      | Agent_core.Error.Api (Llm_provider.Retry.RateLimited _ | (Llm_provider.Retry.Overloaded _ | (Llm_provider.Retry.ServerError _ | (Llm_provider.Retry.AuthError _ | (Llm_provider.Retry.AuthorizationError _ | (Llm_provider.Retry.PaymentRequired _ | (Llm_provider.Retry.InvalidRequest _ | (Llm_provider.Retry.NotFound _ | (Llm_provider.Retry.ContextOverflow _ | (Llm_provider.Retry.InputCapacity _ | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _))))))))))
                      | Agent_core.Error.Provider _ | Agent_core.Error.Agent _
                      | Agent_core.Error.Mcp _ | Agent_core.Error.Config _
                      | Agent_core.Error.Serialization _ | Agent_core.Error.Io _
                      | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _ | Agent_core.Error.Internal _
                      | Agent_core.Error.Internal_carried _ -> ());
                  let is_server_parse_rejection = EC.is_server_rejected_parse_error err in
                  let is_provider_wire_error = EC.is_provider_wire_error err in
                  Otel_metric_store.inc_counter
                    Keeper_metrics.(to_string Turns)
                    ~labels:
                      [ "keeper", meta.name
                      ; ( "outcome"
                        , match provider_rest with
                          | Some _ -> "rested"
                          | None -> "failure" )
                      ]
                    ();
                  (if EC.is_provider_timeout_error err
                   then
                     (* The FSM's from-state is the event bus's pending-tool
                        count (the authoritative value, per drain): [>0] means
                        the turn was in [Awaiting_tool_result] when the
                        provider operation timed out. Hardcoding [Streaming]
                        here recorded a false from-state for exactly the hang
                        this escape exists for (#29230) — the classifier then
                        had no arm for it and the audit trail lost the
                        action. The branches are separate because the state
                        is a GADT; both emit the same terminal Cancelled. *)
                     if Turn_fsm_laws.ToolBus.waiting pending_tool_count then
                       Keeper_turn_fsm.emit_transition
                         ~keeper_name:meta.name
                         ~turn_id:keeper_turn_id
                         ~prev:Keeper_turn_fsm.Awaiting_tool_result
                         (Keeper_turn_fsm.Cancelled
                            Keeper_turn_fsm.Cancelled_provider_timeout)
                     else
                       Keeper_turn_fsm.emit_transition
                         ~keeper_name:meta.name
                         ~turn_id:keeper_turn_id
                         ~prev:Keeper_turn_fsm.Streaming
                         (Keeper_turn_fsm.Cancelled
                            Keeper_turn_fsm.Cancelled_provider_timeout)
                   else
                     let fsm_failure_reason =
                       if EC.is_receipt_lost_error err
                       then
                         Keeper_turn_fsm.Failure_receipt_lost
                           { primary_error = e_str; fallback_path = None }
                       else
                         (* Every remaining failure out of Streaming is reported as
                            a provider error, including the ones that are ours.
                            The two are not told apart here, and nothing upstream
                            stops them from being: {!Turn_fsm} admits every failure reason out of
                            an active state through
                            [_, Any (Failed _) when is_active from_state], which
                            names the event [GenericFail]. A masc-internal failure
                            given [Failure_runtime_error] here would be allowed and
                            would report GenericFail where it now reports
                            ProviderError. That is the open question, and it is
                            about which event operators should count, not about
                            what the machine permits — #33671.

                            Until it is answered an internal failure rides the
                            provider edge and says what it really is in [kind] —
                            "internal" rather than "provider". 54 turns took that
                            path on 2026-09-06 (grep [masc_agent_core_error] in the
                            system log). *)
                         Keeper_turn_fsm.Failure_provider_error
                           { kind = Agent_core.Error.(category err |> category_label)
                           ; detail = short_preview e_str
                           }
                     in
                     (* Same reasoning as the timeout branch above: the
                        from-state must reflect the pending-tool count, not
                        an assumed [Streaming]. *)
                     if Turn_fsm_laws.ToolBus.waiting pending_tool_count then
                       Keeper_turn_fsm.emit_transition
                         ~keeper_name:meta.name
                         ~turn_id:keeper_turn_id
                         ~prev:Keeper_turn_fsm.Awaiting_tool_result
                         (Keeper_turn_fsm.Failed fsm_failure_reason)
                     else
                       Keeper_turn_fsm.emit_transition
                         ~keeper_name:meta.name
                         ~turn_id:keeper_turn_id
                         ~prev:Keeper_turn_fsm.Streaming
                         (Keeper_turn_fsm.Failed fsm_failure_reason));
                  let log_keeper_cycle_end, cycle_end =
                    match provider_rest with
                    | Some rest ->
                      ( Log.Keeper.info
                      , Printf.sprintf
                          "rested until=%.0f waiting_on=%s"
                          rest.Keeper_turn_driver.release_at
                          rest.Keeper_turn_driver.waiting_on )
                    | None ->
                      ( (if EC.should_warn_keeper_cycle_failed err
                         then Log.Keeper.warn
                         else Log.Keeper.error)
                      , "FAILED" )
                  in
                  (* [final_execution.runtime_id] names the assignment this
                     cycle was budgeted under, except on a cycle that took a
                     deferred suffix: that execution is keyed by the
                     suffix's first runtime, so [lane=] takes the deferring
                     assignment from [deferred_runtime_lane] instead. Neither
                     is necessarily the concrete candidate
                     [attempt_runtime_candidates] dispatched: a lane keyed by
                     one runtime id walks a different candidate first when
                     the head rests or a deferred suffix starts elsewhere.
                     [keeper_cycle_failed_runtime_attribution] takes
                     [runtime=] from the last dispatched entry of
                     [turn_state.runtime_attempt_errors] (never from a
                     pre-dispatch refusal and never from the execution
                     record), reports the lane key as its own [lane=] field,
                     and names the candidate whose error [error=] carries as
                     [error_origin=], which can be an earlier candidate than
                     [runtime=]. [cycle_latency=] measures the whole
                     execution, every candidate included, not the reported
                     candidate alone. *)
                  let runtime_attribution =
                    keeper_cycle_failed_runtime_attribution
                      ~entry_deferred_runtime_lane:deferred_runtime_lane
                      ~deferred_runtime_lane:turn_state.deferred_runtime_lane
                      ~lane_runtime_id:final_execution.runtime_id
                      ~runtime_attempt_errors:turn_state.runtime_attempt_errors
                      ~lane_terminal_error:turn_state.lane_terminal_error
                  in
                  log_keeper_cycle_end
                    ~keeper_name:meta.name
                    ~category:Log.Turn
                    "%s: keeper cycle %s runtime=%s lane=%s error_origin=%s \
                     attempts=%s deferred_next_runtime=%s \
                     max_context=%d context_budget=%d \
                     budget_runtime=%s runtime_budget=%d requested_override=%s system_and_user_bytes=%s \
                     transmitted_bytes=%s cycle_latency=%dms%s error=%s"
                    meta.name
                    cycle_end
                    (keeper_cycle_failed_runtime_to_string
                       runtime_attribution.reported_runtime)
                    runtime_attribution.lane_runtime_id
                    (keeper_cycle_failed_terminal_origin_to_string
                       runtime_attribution.terminal_error_origin)
                    (runtime_attempt_errors_to_string runtime_attribution.attempts)
                    runtime_attribution.deferred_next_runtime_id
                    final_execution.max_context
                    final_execution.max_context_resolution.effective_budget
                    final_execution.max_context_resolution.budget_runtime_id
                    final_execution.max_context_resolution.runtime_budget
                    (match
                       final_execution.max_context_resolution.requested_override
                     with
                     | Some requested -> string_of_int requested
                     | None -> "none")
                    (* A turn refused before its prompt was built sent no
                       system prompt; a count would claim one. [world_state]
                       and [user_message] are the parts rendered here, before
                       a request re-renders the world for its offered tools
                       and [run_turn] appends the completion line, so the sum
                       is an estimate. *)
                    (match !sent_system_prompt_bytes with
                     | Some system_bytes ->
                       string_of_int
                         (system_bytes
                          + String.length world_state
                          + String.length user_message)
                     | None -> "not_sent")
                    (* The request the [error_origin=] candidate composed
                       last, its carried messages only (RFC-0521 §4.3). The
                       carried range line prints only an attempt's first
                       request, so a refusal mid-run is sized here. *)
                    (Keeper_turn_driver.composed_request_to_string
                       (match turn_state.lane_terminal_error with
                        | Some (terminal : Keeper_turn_driver.lane_terminal_error) ->
                          terminal.last_composed_request
                        | None -> Keeper_turn_driver.Not_composed))
                    latency_ms
                    (if Option.is_some provider_rest
                     then
                       if is_seat_contention_rest
                       then " (shared account seat busy, the refused attempt had no \
                             tool effect; not counted as a turn failure)"
                       else " (provider-stated quota, the refused attempt had no \
                             tool effect; not counted as a turn failure)"
                     else if is_provider_wire_error
                    then " (provider wire error, counts toward crash threshold)"
                    else if is_server_parse_rejection
                      then " (server parse rejection, counts toward crash threshold)"
                     else if is_transient
                     then " (transient, cooldown preserved)"
                     else if EC.should_warn_keeper_cycle_failed err
                     then " (policy handled)"
                     else "")
                    (short_preview e_str);
                  (match provider_rest with
                   | Some _ -> ()
                   | None ->
                     Otel_metric_store.inc_counter
                       Keeper_metrics.(to_string Agent_coreExecutionErrors)
                       ~labels:[ "keeper", meta.name; "phase", Keeper_agent_core_execution_error_phase.(to_label Cycle_failed) ]
                       ());
                  let updated_meta =
                    Keeper_unified_metrics.update_metrics_from_failure
                      meta
                      ~latency_ms
                      ~observation
                      ~reason:e_str
                      ~ended:
                        (match provider_rest with
                         | Some _ -> Keeper_unified_metrics.Rested_cycle
                         | None -> Keeper_unified_metrics.Failed_cycle)
                      ~core_error:err
                      ()
                  in
                  let e_str = Agent_core.Error.to_string err in
                  let terminal_reason =
                    Keeper_turn_terminal.of_failure
                      ~raw_error:e_str
                      err
                  in
                  let failure_cause = Keeper_turn_failure_cause.of_core_error err in
                  Keeper_unified_metrics.append_decision_record
                    ~config
                    ~meta:updated_meta
                    ~keeper_turn_id
                    ~turn_ctx_cell
                    ~observation
                    ~latency_ms
                    ~turn_end:
                      (match provider_rest with
                       | Some _ -> Keeper_unified_metrics_decision.Ended_rested failure_cause
                       | None -> Keeper_unified_metrics_decision.Ended_failed failure_cause)
                    ~lane
                    ~degraded_retry_applied
                    ~degraded_retry_deferred
                    ~error:e_str
                    ~terminal_reason
                    (* The runtime walk's own name for the last candidate it
                       dispatched: the same attempt list
                       [runtime_attribution] above reports on the log line.
                       The record takes the walk's report or nothing. *)
                    ?executed_runtime_id:
                      (match runtime_attribution.reported_runtime with
                       | Dispatched_candidate runtime_id -> Some runtime_id
                       | No_candidate_dispatched -> None)
                    ();
                  let committed =
                    commit_turn_with_attempt_spend
                      ~config
                      ~keeper_turn_id
                      ~before:meta
                      ~attempt_spend
                      ~settled_start
                      updated_meta
                  in
                  Otel_metric_store.inc_counter
                    Keeper_metrics.(to_string FailureRoute)
                    ~labels:
                      [ "keeper", meta.name
                      ; (* Internal observability — real runtime identity on a metric label, not a redacted public surface *)
                        "runtime", final_execution.runtime_id
                      ; "route", Keeper_runtime_failure_route.route_kind_label failure_route
                      ; "class", Keeper_runtime_failure_route.route_class_label failure_route
                      ]
                    ();
                  let turn_result =
                    match provider_rest with
                    | Some rest ->
                      (* The streak, the registry failure cause and Health
                         stay as they were: a rest is not a failure, and not a
                         success either. *)
                      Ok
                        (Turn_rested
                           { meta = committed
                           ; rest
                           ; deferred_runtime_lane = turn_state.deferred_runtime_lane
                           })
                    | None ->
                      Otel_metric_store.inc_counter
                        Keeper_metrics.(to_string WriteMetaCycleFailures)
                        ~labels:[ "keeper", meta.name; "site", Keeper_write_meta_cycle_failure_site.(to_label Turn_failure) ]
                        ();
                      (* Every failure follows the ordinary typed route, including
                         an incomplete tool transcript: a past structural defect is
                         evidence, not a scheduling gate. Boot-time
                         [Keeper_transcript_tail_recovery] closes the open cycles a
                         process death leaves behind. Capacity failures (context
                         overflow, request-body caps, serving-input rejection) also
                         route here. #26545 bounds conversation history;
                         whole-request provider fit is tracked separately in #26551.
                         Exhausted failures remain visible without dispatching a
                         second LLM call. *)
                      let source_disposition =
                        match failure_release_at with
                        | Some at -> Response_releases_at at
                        | None -> Follow_failure_route in
                      exact_failure_execution :=
                        Some
                          ( final_execution.runtime_id
                          , failure_route
                          , source_disposition );
                      (* The Owner commit above must finish before this live
                         observation replaces the registry's failure cause. *)
                      Keeper_unified_turn_failure.record_failure_observation
                        ~config
                        ~meta
                        ~terminal_reason
                        ~err
                        ~error_text:e_str
                        ~terminal_error_origin:runtime_attribution.terminal_error_origin;
                      Error err
                  in
                  (* Emit turn_completed telemetry on all exit paths
                     after Agent.run() — success path emits via
                     Keeper_unified_turn_success → keeper_unified_metrics_snapshot;
                     failure path emits here directly. *)
                  Otel_metric_store.inc_counter
                    Keeper_metrics.(to_string TurnCompleted)
                    ~labels:[("keeper", meta.name)]
                    ();
                  turn_result, turn_state)
                | Ok result ->
                  (match
                     require_last_execution_for_finalize
                       ~keeper_name:meta.name
                       turn_state
                   with
                   | Error missing_err -> Error missing_err, turn_state
                   | Ok final_execution ->
                     finalize_trajectory_acc
                          ~config
                          ~keeper_name:meta.name
                          trajectory_acc
                          Trajectory.Completed;
                  (* Only the success handler can complete the audit. It
                     retains a prefix if a tool return is missing. *)
                  let success =
                    let execution_outcome =
                      Keeper_execution_outcome.create ~lane result
                    in
                    Keeper_unified_turn_success.handle
                      ~pending_tool_count
                      ~config
                      ~meta
                      ~turn_ctx_cell
                      ~observation
                      ~latency_ms
                      ~degraded_retry_applied
                      ~degraded_retry_deferred
                      ~keeper_turn_id
                      ~spend:attempt_spend
                      ~settled_start
                      execution_outcome
                  in
                  (match success with
                   | Keeper_unified_turn_success.Completed updated_meta ->
                     Ok
                       (turn_success_of_stop_reason
                          ~meta:updated_meta
                          result.Keeper_agent_run.stop_reason),
                     turn_state))))
                     )
  in
  let append_phase_gate_decision_for_gate turn_plan turn_state =
    Keeper_unified_turn_manifest.append_phase_gate_decision
      ~config
      ~runtime_manifest_context
      ~turn_start
      ~turn_state
      turn_plan
  in
  let phase_gate_outcome, turn_state =
    Keeper_unified_turn_phase_gate.decide_and_record
      ~config
      ~meta
      ~keeper_turn_id
      ~append_phase_gate_decision:append_phase_gate_decision_for_gate
      ~turn_state
      ~registry_base_path
  in
  let failure_of_error ?deferred_runtime_lane error =
    turn_failure_of_error
      ~runtime_id:(Keeper_meta_contract.runtime_id_of_meta meta)
      ~fallback_boundary:Keeper_runtime_failure_route.Masc_execution
      ~exact_failure_execution:!exact_failure_execution
      ~deferred_runtime_lane
      error
  in
  match phase_gate_outcome with
  | Keeper_unified_turn_phase_gate.Phase_gate_cancelled meta ->
    Ok (Turn_cancelled meta)
  | Keeper_unified_turn_phase_gate.Phase_gate_skipped meta ->
    Ok (Turn_skipped meta)
  | Keeper_unified_turn_phase_gate.Phase_gate_terminal_error err ->
    Error (failure_of_error err)
  | Keeper_unified_turn_phase_gate.Phase_gate_proceed ->
    (match Keeper_turn_span.finish ~record:finish_observation (fun () -> main_path turn_state) with
     | Ok success, _ -> Ok success
     | Error error, turn_state ->
       Error
         (failure_of_error
            ?deferred_runtime_lane:turn_state.deferred_runtime_lane
            error))
;;
