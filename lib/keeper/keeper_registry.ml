(** Keeper_registry — Single source of truth for keeper state.

    Core registry ops, atoms, entry management — extracted to
    [Keeper_registry_setup] (godfile decomp). *)

open Keeper_types
open Keeper_meta_contract

(* The failure-reason / turn-phase clusters live in Keeper_registry_types;
   keeper_registry.mli re-exports them with [include module type of], so the
   values and types must come through this structure. *)
include Keeper_registry_types
include Keeper_registry_setup

let set_turn_phase ~observation_token ~base_path name (turn_phase : packed_turn_phase) =
  (* Dispatch via [resolve_turn_phase_transition]: idempotent self-loops do
     not flip [changed] or emit a broadcast, and forbidden transitions raise
     the typed [Turn_phase_transition_violation] carrying the
     [turn_phase_transition_spec_violation] payload directly.  The
     violation branch stays wrapped by [Keeper_fsm_guard_runtime.wrap_unit]
     (PR #14926 pattern) so direct setter rejections keep incrementing
     [masc_fsm_guard_violation_total] — see the [Resolved_turn_violation]
     arm below. *)
  let now = Time_compat.now () in
  let changed =
    update_entry_if_registered ~base_path name (fun e ->
      let e', changed =
        update_current_turn ~observation_token e (fun obs ->
          match resolve_turn_phase_transition ~from:obs.turn_phase ~target:turn_phase with
          | Resolved_turn_idempotent -> obs
          | Resolved_turn_transition _ ->
            { (stamp_turn_progress ~now ~event_kind:"turn_phase" obs) with
              turn_phase
            }
          | Resolved_turn_violation violation ->
            (* #14926: route the violation raise through [wrap_unit] so the
               guard's Otel_metric_store counter [metric_fsm_guard_violation]
               (action=turn_phase_transition, stage=guard) keeps firing for
               forbidden transitions reached via this setter.  The inner raise
               is the typed [Turn_phase_transition_violation]; [wrap_unit]
               catches every exception, so it still bumps the counter.  The
               trailing [obs] is unreachable (a no-op transition is the
               correct fallback should [wrap_unit] ever return). *)
            Keeper_fsm_guard_runtime.wrap_unit
              ~action:"turn_phase_transition"
              ~stage:"guard"
              (fun () ->
                 raise_turn_phase_transition_violation
                   ~where:"set_turn_phase"
                   ~from:obs.turn_phase
                   ~to_:turn_phase
                   ~violation);
            obs)
      in
      e', changed)
  in
  if changed then broadcast_composite_changed ~base_path ~name ~ts_unix:now
;;

let mark_turn_provider_attempt_started ~observation_token ~base_path name =
  match get ~base_path name with
  | None | Some { current_turn_observation = None; _ } -> ()
  | Some _ ->
    set_turn_decision_stage
      ~observation_token ~base_path
      name
      Decision_active_tool_policy_selected;
    set_turn_phase ~observation_token ~base_path name (Packed Turn_executing)
;;

let set_turn_selected_runtime ~observation_token ~base_path name selected_runtime =
  let now = Time_compat.now () in
  let changed =
    update_entry_if_registered ~base_path name (fun e ->
      let e', changed =
        update_current_turn ~observation_token e (fun obs ->
          { (stamp_turn_progress ~now ~event_kind:"selected_runtime" obs) with
            selected_runtime
          })
      in
      e', changed)
  in
  if changed then broadcast_composite_changed ~base_path ~name ~ts_unix:now
;;


let mark_turn_finished ?outcome ~observation_token ~base_path name =
  (* Terminal turn lifecycle step: freeze [current_turn_observation] into
     [last_completed_turn] and clear the live observation.  This is
     intentionally NOT routed through [set_turn_phase_direct]: it mutates the
     turn container (Some -> None) rather than transitioning the turn_phase
     sub-FSM.  It remains a separate, justified channel; the drift audit
     concern is the phase-transition setters that were duplicating resolver
     logic. *)
  let completed_turn_to_record = ref None in
  let now = Time_compat.now () in
  let changed =
    update_entry_if_registered ~base_path name (fun e ->
      match e.current_turn_observation with
      | None -> e, false
      | Some obs when not (Keeper_turn_observation_token.equal
                            observation_token obs.observation_token) -> e, false
      | Some obs ->
        completed_turn_to_record := Some
          { Keeper_transition_audit.turn_id = obs.turn_id
          ; started_at = obs.started_at
          ; ended_at = now
          ; outcome =
              (match outcome with
               | Some outcome -> outcome
               | None -> completed_turn_outcome_of_observation obs)
          ; wake = Some (observe_turn_wake obs.wake)
          };
        let last_completed_turn = Some
          { ct_turn_id = obs.turn_id
          ; ct_started_at = obs.started_at
          ; ct_ended_at = now
          ; ct_decision_stage = obs.decision_stage
          ; ct_selected_runtime = obs.selected_runtime
          ; ct_wake = obs.wake
          }
        in
        let meta =
          { e.meta with runtime =
              { e.meta.runtime with usage =
                  { e.meta.runtime.usage with last_turn_ts = now } } }
        in
        (* A wake received during this turn belongs to pending input, not to
           the finishing observation. Only the heartbeat sleep consumes it. *)
        { e with meta; current_turn_observation = None; last_completed_turn }, true)
  in
  if changed then
    Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Telemetry;
  if changed then
    Option.iter
      (Keeper_transition_audit.record_completed_turn ~keeper_name:name)
      !completed_turn_to_record;
  if changed then broadcast_composite_changed ~base_path ~name ~ts_unix:now
;;

let record_skip_reasons ~base_path name ~reasons =
  (* Only stamp when there's at least one reason — empty lists from a
     [Run] verdict path would otherwise overwrite the last legitimate
     skip stamp with a no-op. *)
  if reasons <> []
  then (
    let now = Time_compat.now () in
    match
      update_entry ~base_path name (fun e ->
        { e with last_skip_observation = Some (now, reasons) })
    with
    | Ok () -> ()
    | Error err ->
      Log.Keeper.warn
        "%s: failed to record skip reasons: %s"
        name
        (registry_entry_validation_error_to_string err))
;;

let touch_last_turn_ts ~base_path name =
  let now = Time_compat.now () in
  match
    update_entry ~base_path name (fun e ->
      let runtime = e.meta.runtime in
      let usage = runtime.usage in
      { e with
        meta =
          { e.meta with
            runtime = { runtime with usage = { usage with last_turn_ts = now } }
          }
      })
  with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to touch last_turn_ts: %s"
      name
      (registry_entry_validation_error_to_string err)
;;

let increment_turn_failures_for_base_path ~base_path name =
  match
    update_entry_for_base_path ~base_path name (fun e ->
      let turn_failure_streak =
        match e.turn_failure_streak with
        | None -> ({ count = 1; since = Some (Time_compat.now ()) } : turn_failure_streak)
        | Some streak -> { streak with count = streak.count + 1 }
      in
      { e with turn_failure_streak = Some turn_failure_streak })
  with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to increment turn failures: %s"
      name
      (registry_entry_validation_error_to_string err)
;;

let increment_turn_failures ~base_path name =
  increment_turn_failures_for_base_path ~base_path:(Registry_base_path.of_input_exn base_path) name
;;

let reset_turn_failures ~base_path name =
  match update_entry ~base_path name (fun e -> { e with turn_failure_streak = None }) with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to reset turn failures: %s"
      name
      (registry_entry_validation_error_to_string err)
;;

let get_turn_failures_for_base_path ~base_path name =
  match get_for_base_path ~base_path name with
  | Some { turn_failure_streak = Some { count; since = _ }; _ } -> count
  | Some { turn_failure_streak = None; _ } -> 0
  | None -> 0
;;

let get_turn_failures ~base_path name =
  get_turn_failures_for_base_path ~base_path:(Registry_base_path.of_input_exn base_path) name
;;

let is_running ~base_path name =
  (* Enumerate every [Keeper_state_machine.phase] variant so the
     compiler flags any new phase added to the FSM.

     [is_running] answers the operator-facing question "is this keeper
     currently running?" and treats only [Running] as such; a failing
     turn or heartbeat is a failure observation, not a phase. The other
     phases (Offline, Draining, Paused, Stopped, Crashed, Restarting)
     yield [false] here. A future phase variant (e.g. a hypothetical [Migrating] or
     [Healing]) would silently inherit [false] under the previous
     [Some _ -> false] catch-all without a review point on whether
     the new phase should count as "running" for any downstream
     consumer.

     Same FSM Sparse Match anti-pattern fix as PRs #14716, #14790,
     #14806, #14810, #14816, #14823, #14829, #14842, #14849. *)
  match get ~base_path name with
  | Some { phase = Running; _ } -> true
  | Some
      { phase =
          ( Offline
          | Draining
          | Paused
          | Stopped
          | Crashed
          | Restarting )
      ; _
      } -> false
  | None -> false
;;

(** True if the keeper has ANY registry entry (regardless of state).
    Used by reconcile to avoid re-launching Crashed keepers. *)
let is_registered ~base_path name = Option.is_some (get ~base_path name)

let count_running ?base_path () =
  match base_path with
  | None -> Atomic.get running_count_atomic
  | Some expected ->
    let expected = canonical_base_path_exn expected in
    StringMap.fold
      (fun _k v acc ->
         if String.equal expected v.base_path && v.phase = Running then acc + 1 else acc)
      (Atomic.get registry)
      0
;;

let record_crash ~base_path name ts msg =
  let update_entry_unit ~base_path name f =
    ignore (update_entry ~base_path name f)
  in
  Error_tracking.record_crash ~base_path name ts msg ~update_entry:update_entry_unit
;;

let set_last_error_exact entry err =
  update_entry_exact entry (fun current -> { current with last_error = Some err })
;;

let exact_update_succeeded entry ~site = function
  | Exact_updated -> true
  | Exact_update_missing ->
    Log.Keeper.warn
      "%s: exact registry update skipped because lane is no longer registered site=%s"
      entry.name
      site;
    false
  | Exact_update_replaced ->
    Log.Keeper.warn
      "%s: exact registry update retained newer same-name lane site=%s"
      entry.name
      site;
    false
  | Exact_update_invalid validation_error ->
    Log.Keeper.warn
      "%s: exact registry update validation failed site=%s error=%s"
      entry.name
      site
      (registry_entry_validation_error_to_string validation_error);
    false
;;

let set_failure_reason_exact entry ~site reason =
  update_entry_exact entry (fun latest ->
    { latest with
      last_failure_reason = reason
    ; last_failure_at = Option.map (fun _ -> Time_compat.now ()) reason
    })
  |> exact_update_succeeded entry ~site
;;

let record_heartbeat_failure_exact entry ~consecutive =
  let now = Time_compat.now () in
  update_entry_exact entry (fun latest ->
    let first_failed_at =
      match latest.heartbeat_failure with
      | Some { first_failed_at; _ } -> first_failed_at
      | None -> now
    in
    { latest with
      heartbeat_failure = Some { consecutive; first_failed_at; last_failed_at = now }
    })
  |> exact_update_succeeded entry ~site:"heartbeat_failure"
;;

let clear_heartbeat_failure_exact entry =
  update_entry_exact entry (fun latest -> { latest with heartbeat_failure = None })
  |> exact_update_succeeded entry ~site:"heartbeat_failure_recovery"
;;

let started_at ~base_path name =
  match get ~base_path name with
  | Some entry -> Some entry.started_at
  | None -> None
;;

let set_started_at_for_test ~base_path name started_at =
  match update_entry ~base_path name (fun entry -> { entry with started_at }) with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to set started_at test fixture: %s"
      name
      (registry_entry_validation_error_to_string err)
;;

type wakeup_intent =
  | Reactive_signal
  | Scheduled_signal
  | Hitl_resolution
  | Broadcast_signal
  | Attention_result
  | Runtime_parameter_change

let wakeup_intent_to_wire = function
  | Reactive_signal -> "reactive_signal"
  | Scheduled_signal -> "scheduled_signal"
  | Hitl_resolution -> "hitl_resolution"
  | Broadcast_signal -> "broadcast_signal"
  | Attention_result -> "attention_result"
  | Runtime_parameter_change -> "runtime_parameter_change"
;;

type wakeup_outcome =
  | Signaled
  | Deferred_unregistered
  | Deferred_not_running of Keeper_state_machine.phase
  | Deferred_lifecycle of Keeper_lifecycle_admission.autonomous_denial

let record_lifecycle_wakeup_denial ~intent (entry : registry_entry) denial =
  let reason = Keeper_lifecycle_admission.autonomous_denial_to_wire denial in
  let intent = wakeup_intent_to_wire intent in
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string LifecycleDispatchRejections)
    ~labels:
      [ "keeper", entry.name
      ; "event", "registry_wakeup"
      ; "reason", reason
      ; "intent", intent
      ]
    ();
  Log.Keeper.info
    "%s: registry wake deferred by lifecycle admission intent=%s reason=%s"
    entry.name
    intent
    reason
;;

let wakeup_running_entry ~intent (entry : registry_entry) =
  let lifecycle_state =
    Keeper_lifecycle_admission.state
      ~paused:entry.meta.paused
      ~latched_reason:entry.meta.latched_reason
  in
  match Keeper_lifecycle_admission.admit_autonomous lifecycle_state with
  | Keeper_lifecycle_admission.Autonomous_denied denial ->
    record_lifecycle_wakeup_denial ~intent entry denial;
    Deferred_lifecycle denial
  | Keeper_lifecycle_admission.Autonomous_admitted ->
    (* Exhaustive on purpose: a new phase must state whether a wake reaches it.
       [Running] is the phase [derive_phase] produces while [fiber_alive]
       holds with no stop or pause, so it is the one that can receive the
       hint. Every other phase either has no fiber to signal or is mid-operation.

       A failed turn leaves the keeper Running with a failure observation.
       Refusing the wake then would deadlock it: only a turn clears the
       observation, and only a wake starts a turn. Measured 2026-08-28: one
       upstream 500 left a keeper refusing 181 wakes over 18 hours while a
       failing phase refused them. *)
    (match entry.phase with
     | Keeper_state_machine.Running ->
       (* tla-lint: allow-mutation: lifecycle-admitted fiber hint signal *)
       Atomic.set entry.fiber_wakeup true;
       Signaled
     | Keeper_state_machine.Offline
     | Keeper_state_machine.Crashed
     | Keeper_state_machine.Restarting
     (* no live fiber to receive the hint *)
     | Keeper_state_machine.Draining
     (* a fiber is mid-operation; waking races it *)
     | Keeper_state_machine.Paused
     | Keeper_state_machine.Stopped ->
       (* operator authority, and the terminal phase *)
       Deferred_not_running entry.phase)
;;

let wakeup_running_for_base_path ~intent ~base_path name =
  match StringMap.find_opt (registry_key_for_base_path ~base_path name) (Atomic.get registry) with
  | None -> Deferred_unregistered
  | Some entry -> wakeup_running_entry ~intent entry
;;

let wakeup_running ~intent ~base_path name =
  wakeup_running_for_base_path ~intent
    ~base_path:(Registry_base_path.of_input_exn base_path) name
;;

type exact_wakeup_outcome =
  | Exact_wake_signaled
  | Exact_wake_missing
  | Exact_wake_replaced
  | Exact_wake_not_running of Keeper_state_machine.phase
  | Exact_wake_lifecycle_denied of Keeper_lifecycle_admission.autonomous_denial
  | Exact_wake_lifecycle_reserved of Keeper_lifecycle_reservation.snapshot

let wakeup_running_exact ~intent (expected : registry_entry) =
  let base_path = Registry_base_path.of_entry expected in
  let name = expected.name in
  Keeper_lifecycle_reservation.with_key_lock_for_base_path ~base_path ~keeper_name:name (fun () ->
    match Keeper_lifecycle_reservation.authorize_for_base_path ~base_path ~keeper_name:name () with
    | Error owner -> Exact_wake_lifecycle_reserved owner
    | Ok () ->
      let key = registry_key_for_base_path ~base_path name in
      (match StringMap.find_opt key (Atomic.get registry) with
       | None -> Exact_wake_missing
       | Some current
         when not
                (Keeper_lane.Id.equal
                   (Keeper_lane.id current.lane)
                   (Keeper_lane.id expected.lane)) ->
         Exact_wake_replaced
       | Some current ->
         (match wakeup_running_entry ~intent current with
          | Signaled -> Exact_wake_signaled
          | Deferred_unregistered -> Exact_wake_missing
          | Deferred_not_running phase -> Exact_wake_not_running phase
          | Deferred_lifecycle denial -> Exact_wake_lifecycle_denied denial)))
;;

type cadence_sleeper_wakeup_outcome =
  | Cadence_sleeper_signaled
  | Cadence_sleeper_missing
  | Cadence_sleeper_replaced
  | Cadence_sleeper_in_flight
  | Cadence_sleeper_awake
  | Cadence_sleeper_inactive of Keeper_state_machine.phase
  | Cadence_sleeper_lifecycle_denied of
      Keeper_lifecycle_admission.autonomous_denial
  | Cadence_sleeper_lifecycle_reserved of
      Keeper_lifecycle_reservation.snapshot

let wakeup_cadence_sleeper_exact (expected : registry_entry) =
  let base_path = Registry_base_path.of_entry expected in
  let name = expected.name in
  Keeper_lifecycle_reservation.with_key_lock_for_base_path ~base_path ~keeper_name:name (fun () ->
    match Keeper_lifecycle_reservation.authorize_for_base_path ~base_path ~keeper_name:name () with
    | Error owner -> Cadence_sleeper_lifecycle_reserved owner
    | Ok () ->
      let key = registry_key_for_base_path ~base_path name in
      (match StringMap.find_opt key (Atomic.get registry) with
       | None -> Cadence_sleeper_missing
       | Some current
         when not
                (Keeper_lane.Id.equal
                   (Keeper_lane.id current.lane)
                   (Keeper_lane.id expected.lane)) ->
         Cadence_sleeper_replaced
       | Some current ->
         let lifecycle_state =
           Keeper_lifecycle_admission.state
             ~paused:current.meta.paused
             ~latched_reason:current.meta.latched_reason
         in
         (match Keeper_lifecycle_admission.admit_autonomous lifecycle_state with
          | Keeper_lifecycle_admission.Autonomous_denied denial ->
            record_lifecycle_wakeup_denial
              ~intent:Runtime_parameter_change
              current
              denial;
            Cadence_sleeper_lifecycle_denied denial
          | Keeper_lifecycle_admission.Autonomous_admitted ->
            (match current.phase with
             | Keeper_state_machine.Running ->
               (match current.current_turn_observation with
                | Some _ -> Cadence_sleeper_in_flight
                | None ->
                  (* tla-lint: allow-mutation: cadence sleep handshake — CAS
                     consumes only an active inter-cycle sleeper. *)
                  if Atomic.compare_and_set current.cadence_sleeping true false
                  then (
                    Dashboard_observation_commit.written ~base_path:current.base_path
                      ~scope:`Workspace `Telemetry;
                    Cadence_sleeper_signaled)
                  else Cadence_sleeper_awake)
             | (Keeper_state_machine.Offline | Keeper_state_machine.Draining | Keeper_state_machine.Paused | Keeper_state_machine.Stopped | Keeper_state_machine.Crashed | Keeper_state_machine.Restarting) as phase -> Cadence_sleeper_inactive phase))))
;;

let fiber_health_of ~base_path name =
  match StringMap.find_opt (registry_key ~base_path name) (Atomic.get registry) with
  | None -> Fiber_unknown
  | Some entry ->
    (match entry.phase with
     | Crashed | Restarting -> Fiber_zombie
     | Stopped ->
       if lane_has_exited entry then Fiber_unknown else Fiber_alive
     | Offline -> Fiber_unknown
     | Running | Paused | Draining ->
       (match Eio.Promise.peek entry.done_p with
        | None -> Fiber_alive
        | Some `Stopped ->
          if lane_has_exited entry then Fiber_unknown else Fiber_alive
        | Some (`Crashed _) ->
          if not (lane_has_exited entry) then Fiber_alive else Fiber_zombie))
;;

let crash_log_of ~base_path name =
  match get ~base_path name with
  | Some entry -> entry.crash_log
  | None -> []
;;

let restore_supervisor_state ~base_path name ~restart_count ~crash_log =
  Error_tracking.restore_supervisor_state
    ~base_path
    name
    ~restart_count
    ~crash_log
    ~update_entry:update_entry_unit
;;

let cleanup_tracking_entry current =
  { current with
    tool_usage = StringMap.empty
  ; board_cursor_ts = 0.0
  ; board_cursor_post_id = None
  ; board_queued_events = []
  }
;;

let cleanup_tracking_exact_for_lifecycle token (entry : registry_entry) =
  update_entry_exact_for_lifecycle token entry cleanup_tracking_entry
;;

let clear () =
  let entries = Atomic.exchange registry StringMap.empty in
  StringMap.iter
    (fun (_ : string) entry -> Keeper_message_measurement_memo.release entry.message_sizes)
    entries;
  Atomic.set running_count_atomic 0
;;

(* -- Board cursor -------------------------------------------------- *)

let get_board_cursor ~base_path name =
  match StringMap.find_opt (registry_key ~base_path name) (Atomic.get registry) with
  | Some entry -> entry.board_cursor_ts, entry.board_cursor_post_id
  | None -> 0.0, None
;;

let set_board_cursor ~base_path name ts post_id =
  match
    update_entry ~base_path name (fun e ->
      { e with board_cursor_ts = ts; board_cursor_post_id = post_id })
  with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to set board cursor: %s"
      name
      (registry_entry_validation_error_to_string err)
;;

(* The cursor read replaces [set_board_cursor] when it moves the cursor over
   events. It also drops the queued Board events the new cursor has passed, in
   the same update: [update_entry] may run the function again on a newer entry,
   so the list is rebuilt from the entry the function receives. *)
let advance_board_cursor ~base_path name ~passed ts post_id =
  match
    update_entry ~base_path name (fun e ->
      { e with
        board_cursor_ts = ts
      ; board_cursor_post_id = Some post_id
      ; board_queued_events =
          List.filter
            (fun (queued : board_queued_event) -> not (passed queued.queued_cursor_token))
            e.board_queued_events
      })
  with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to advance board cursor: %s"
      name
      (registry_entry_validation_error_to_string err)
;;

(* -- Board events the queue has taken ------------------------------ *)

let board_event_recorded (entry : registry_entry) stimulus =
  List.exists
    (fun (queued : board_queued_event) ->
       Keeper_event_queue.admission_identity_equal queued.queued_stimulus stimulus)
    entry.board_queued_events
;;

let board_event_was_queued ~base_path name stimulus =
  match StringMap.find_opt (registry_key ~base_path name) (Atomic.get registry) with
  | None -> false
  | Some entry -> board_event_recorded entry stimulus
;;

let record_board_event_queued ~base_path name ~cursor_token stimulus =
  match cursor_token with
  | None -> ()
  | Some queued_cursor_token ->
    (match StringMap.find_opt (registry_key ~base_path name) (Atomic.get registry) with
     | None -> ()
     | Some _ ->
       let recorded = { queued_stimulus = stimulus; queued_cursor_token } in
       (match
          update_entry ~base_path name (fun e ->
            if board_event_recorded e stimulus
            then e
            else { e with board_queued_events = recorded :: e.board_queued_events })
        with
        | Ok () -> ()
        | Error err ->
          Log.Keeper.warn
            "%s: failed to record queued board event: %s"
            name
            (registry_entry_validation_error_to_string err)))
;;

(* -- Tool usage tracking ------------------------------------------- *)

(* Safe without a mutex: updates go through [update_entry]'s CAS loop, so
   keeper-turn AGENT_CORE callbacks and runtime MCP server callbacks can both
   record usage for the same keeper without clobbering each other. *)
let record_tool_use_for_base_path ~base_path name ~tool_name ~disposition =
  match
    update_entry_for_base_path ~base_path name (fun entry ->
      let e =
        match StringMap.find_opt tool_name entry.tool_usage with
        | Some e -> e
        | None ->
          { count = 0; successes = 0; deferred = 0; failures = 0; last_used_at = 0.0 }
      in
      let updated =
        { count = e.count + 1
        ; successes =
            (match disposition with
             | Tool_result.Completed _ -> e.successes + 1
             | Tool_result.Deferred _ | Tool_result.Failed _ -> e.successes)
        ; deferred =
            (match disposition with
             | Tool_result.Deferred _ -> e.deferred + 1
             | Tool_result.Completed _ | Tool_result.Failed _ -> e.deferred)
        ; failures =
            (match disposition with
             | Tool_result.Failed _ -> e.failures + 1
             | Tool_result.Completed _ | Tool_result.Deferred _ -> e.failures)
        ; last_used_at = Time_compat.now ()
        }
      in
      { entry with tool_usage = StringMap.add tool_name updated entry.tool_usage })
  with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to record tool use for %s: %s"
      name
      tool_name
      (registry_entry_validation_error_to_string err)
;;

let record_tool_use ~base_path name ~tool_name ~disposition =
  record_tool_use_for_base_path ~base_path:(Registry_base_path.of_input_exn base_path)
    name ~tool_name ~disposition
;;

let tool_usage_of ~base_path name =
  match StringMap.find_opt (registry_key ~base_path name) (Atomic.get registry) with
  | None -> []
  | Some entry ->
    StringMap.fold (fun n e acc -> (n, e) :: acc) entry.tool_usage []
    |> List.sort (fun (_, a) (_, b) -> Int.compare b.Keeper_types.count a.Keeper_types.count)
;;

(* Name lookups ([find_by_name], [find_by_name_in_base_path]) live in
   Keeper_registry_lookup.

   Tool usage persistence ([flush], [restore]) lives in
   Keeper_registry_tool_usage_persistence; the CAS-bound write path is
   exposed below as [set_tool_usage_entry]. *)

let set_tool_usage_entry ~base_path ~name ~tool_name (e : tool_call_entry) =
  match
    update_entry ~base_path name (fun ent ->
      { ent with tool_usage = StringMap.add tool_name e ent.tool_usage })
  with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.warn
      "%s: failed to restore tool usage for %s: %s"
      name
      tool_name
      (registry_entry_validation_error_to_string err)
;;

(* ── Event Dispatch ────────────────────────────────────── *)


let execute_entry_action_observability =
  Keeper_registry_entry_action_dispatch.execute_observability
;;


(** Registry mutation is still non-yielding (StringMap lookup + CAS).
    Entry actions run only after [install_entry_if_current_internal], so their
    observability side effects happen after the registry state is
    consistent. *)
let rec dispatch_event_with_audit_internal
          ~base_path
          ?lifecycle_token
          ?expected_lane
          ?events_fired
          ?selected_event
          name
          (event : Keeper_state_machine.event)
  =
  let key = registry_key_for_base_path ~base_path name in
  match StringMap.find_opt key (Atomic.get registry) with
  | None ->
    Error
      (Keeper_state_machine.Invalid_transition
         { from_phase = Keeper_state_machine.Offline
         ; to_phase = Keeper_state_machine.Offline
         ; reason = Printf.sprintf "keeper %s not registered" name
         })
  | Some entry
    when (match expected_lane with
          | None -> false
          | Some lane_id ->
            not (Keeper_lane.Id.equal lane_id (Keeper_lane.id entry.lane))) ->
    Error
      (Keeper_state_machine.Invalid_transition
         { from_phase = entry.phase
         ; to_phase = entry.phase
         ; reason = Printf.sprintf "keeper %s lane ownership changed" name
         })
  | Some entry ->
    let now = Time_compat.now () in
    let result =
        Keeper_state_machine.apply_event
          ~current_phase:entry.phase
          ~conditions:entry.conditions
          ~event
          ~now
    in
    let record_transition_attribution tr =
      Dashboard_attribution.record
        (Keeper_state_machine.attribution_of_transition ~event (Ok tr))
    in
    let registry_write_error ~from_phase ~to_phase err =
      Keeper_state_machine.Invalid_transition
        { from_phase
        ; to_phase
        ; reason =
            Printf.sprintf
              "registry write validation failed for event=%s: %s"
              (Keeper_state_machine.event_to_string event)
              (registry_entry_validation_error_to_string err)
        }
    in
    let reject_dispatch e =
      Dashboard_attribution.record
        (Keeper_state_machine.attribution_of_transition ~event (Error e));
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string LifecycleDispatchRejections)
        ~labels:[ "event", Keeper_state_machine.event_to_string event ]
        ();
      let event_str = Keeper_state_machine.event_to_string event in
      let error_str = Keeper_state_machine.transition_error_to_string e in
      Log.Keeper.emit
        Log.Warn
        ~category:Log.Fsm
        ~details:
          (`Assoc
            [ "event", `String event_str
            ; "error", `String error_str
            ])
        (Printf.sprintf "registry: dispatch_event rejected name=%s error=%s" name error_str);
      Error e
    in
    (match result with
     | Ok tr when tr.new_phase <> tr.prev_phase ->
       let from_phase_str = Keeper_state_machine.phase_to_string tr.prev_phase in
       let to_phase_str = Keeper_state_machine.phase_to_string tr.new_phase in
       let event_str = Keeper_state_machine.event_to_string event in
       let new_seq = entry.transition_seq + 1 in
       (match
          install_entry_if_current_internal
            ?lifecycle_token
            ~observed:entry
            { entry with
              phase = tr.new_phase
            ; conditions = tr.updated_conditions
            ; transition_seq = new_seq
            }
        with
        | Entry_install_invalid err ->
          reject_dispatch
            (registry_write_error
               ~from_phase:tr.prev_phase
               ~to_phase:tr.new_phase
               err)
        | Entry_install_conflict ->
          dispatch_event_with_audit_internal
            ~base_path
            ?lifecycle_token
            ?expected_lane
            ?events_fired
            ?selected_event
            name
            event
        | Entry_install_missing ->
          reject_dispatch
            (Keeper_state_machine.Invalid_transition
               { from_phase = tr.prev_phase
               ; to_phase = tr.prev_phase
               ; reason = Printf.sprintf "keeper %s was unregistered during dispatch" name
               })
        | Entry_install_replaced ->
          reject_dispatch
            (Keeper_state_machine.Invalid_transition
               { from_phase = tr.prev_phase
               ; to_phase = tr.prev_phase
               ; reason = Printf.sprintf "keeper %s lane ownership changed during dispatch" name
               })
        | Entry_installed ->
          record_transition_attribution tr;
          Log.Keeper.emit
            Log.Info
            ~category:Log.Fsm
            ~details:
              (`Assoc
                [ "from_phase", `String from_phase_str
                ; "to_phase", `String to_phase_str
                ; "event", `String event_str
                ])
            (Printf.sprintf
               "registry: phase transition name=%s old=%s new=%s event=%s"
               name
               from_phase_str
               to_phase_str
               event_str);
          (* Record transition in audit ring buffer for dashboard API. *)
          (* DET-OK: absent audit selection falls back to this dispatch event. *)
          let audit_events_fired = Option.value events_fired ~default:[ event ] in
          let audit_selected_event = Option.value selected_event ~default:event in
          Keeper_transition_audit.record_transition
            ~keeper_name:name
            { events_fired = audit_events_fired
            ; selected_event = audit_selected_event
            ; prev_phase = tr.prev_phase
            ; new_phase = tr.new_phase
            ; transition_outcome = "applied"
            ; wall_clock_at_decision = now
            };
          (* Update in-memory running count, lifecycle metric, and state-change
             observer before SSE broadcasts so cancellation during a yielding
             broadcast cannot leave the gauge or observers out of sync. *)
          (match tr.prev_phase, tr.new_phase with
           | ( Running
             , (Offline | Draining | Paused | Stopped | Crashed | Restarting) ) ->
             decr_running_count_clamped ()
           | ( (Offline | Draining | Paused | Stopped | Crashed | Restarting)
             , Running ) -> Atomic.incr running_count_atomic
           | Running, Running -> ()
           | ( (Offline | Draining | Paused | Stopped | Crashed | Restarting)
             , (Offline | Draining | Paused | Stopped | Crashed | Restarting) )
             -> ());
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string LifecycleTransitions)
            ~labels:
              [ "keeper", name
              ; "from_phase", Keeper_state_machine.phase_to_string tr.prev_phase
              ; "to_phase", Keeper_state_machine.phase_to_string tr.new_phase
              ]
            ();
          notify_state_change_observer ~base_path:entry.base_path Lifecycle_phase_changed;
          (* Broadcast phase transition to SSE subscribers *)
          (try
             Option.iter
               (fun about ->
                 Sse.broadcast ~about
                   (`Assoc
                       [ "type", `String "keeper_phase_changed"
                       ; "name", `String name
                       ; ( "prev_phase"
                         , `String (Keeper_state_machine.phase_to_string tr.prev_phase) )
                       ; "new_phase", `String (Keeper_state_machine.phase_to_string tr.new_phase)
                       ; "event", `String (Keeper_state_machine.event_to_string event)
                       ; "ts_unix", `Float now
                       ]))
               (Keeper_event_topic.of_keeper_name name)
           with
           | Eio.Cancel.Cancelled _ as e -> raise e
           | exn -> record_phase_broadcast_failure ~name exn);
          (* TLA+ trace emission (MASC_TLA_TRACE=1) *)
          if Keeper_trace_emit.enabled ()
          then
            Keeper_trace_emit.emit_transition
              ~keeper_name:name
              ~base_path:entry.base_path
              ~seq:new_seq
              ~event
              ~prev_phase:tr.prev_phase
              ~new_phase:tr.new_phase
              ~conditions_after:tr.updated_conditions
              ~restart_count:entry.restart_count;
          List.iter
            (execute_entry_action_observability ~name ~phase:tr.new_phase ~ts_unix:now)
            tr.entry_actions;
          (* Composite-lifecycle SSE envelope.
             The body carries only the keeper name and observation timestamp;
             subscribers re-fetch [/api/v1/keepers/:name/composite] for the
             full snapshot so the "single writer, pull observers" invariant
             is preserved. *)
          broadcast_composite_changed ~base_path:entry.base_path ~name ~ts_unix:now;
          Ok tr)
     | Ok tr ->
       (* No phase change — still update conditions *)
       let new_seq = entry.transition_seq + 1 in
       (match
          install_entry_if_current_internal
            ?lifecycle_token
            ~observed:entry
            { entry with
              conditions = tr.updated_conditions
            ; transition_seq = new_seq
            }
        with
        | Entry_install_invalid err ->
          reject_dispatch
            (registry_write_error
               ~from_phase:tr.prev_phase
               ~to_phase:tr.new_phase
               err)
        | Entry_install_conflict ->
          dispatch_event_with_audit_internal
            ~base_path
            ?lifecycle_token
            ?expected_lane
            ?events_fired
            ?selected_event
            name
            event
        | Entry_install_missing ->
          reject_dispatch
            (Keeper_state_machine.Invalid_transition
               { from_phase = tr.prev_phase
               ; to_phase = tr.prev_phase
               ; reason = Printf.sprintf "keeper %s was unregistered during dispatch" name
               })
        | Entry_install_replaced ->
          reject_dispatch
            (Keeper_state_machine.Invalid_transition
               { from_phase = tr.prev_phase
               ; to_phase = tr.prev_phase
               ; reason = Printf.sprintf "keeper %s lane ownership changed during dispatch" name
               })
        | Entry_installed ->
          record_transition_attribution tr;
          if Keeper_trace_emit.enabled ()
          then
            Keeper_trace_emit.emit_transition
              ~keeper_name:name
              ~base_path:entry.base_path
              ~seq:new_seq
              ~event
              ~prev_phase:tr.prev_phase
              ~new_phase:tr.new_phase
              ~conditions_after:tr.updated_conditions
              ~restart_count:entry.restart_count;
          broadcast_composite_changed ~base_path:entry.base_path ~name ~ts_unix:now;
          Ok tr)
     | Error e -> reject_dispatch e)
;;

let dispatch_event_with_audit
      ~base_path
      ?events_fired
      ?selected_event
      name
      event
  =
  dispatch_event_with_audit_internal
    ~base_path:(Registry_base_path.of_input_exn base_path)
    ?events_fired
    ?selected_event
    name
    event
;;

let dispatch_event_exact (entry : registry_entry) event =
  dispatch_event_with_audit_internal
    ~base_path:(Registry_base_path.of_entry entry)
    ~expected_lane:(Keeper_lane.id entry.lane)
    entry.name
    event
;;

let dispatch_event_exact_for_lifecycle token (entry : registry_entry) event =
  dispatch_event_with_audit_internal
    ~base_path:(Registry_base_path.of_entry entry)
    ~lifecycle_token:token
    ~expected_lane:(Keeper_lane.id entry.lane)
    entry.name
    event
;;

let dispatch_event ~base_path name event =
  dispatch_event_with_audit ~base_path name event
;;

let dispatch_result_and_log name event = function
  | Ok _ -> ()
  | Error e ->
    let reason_label =
      match e with
      | Keeper_state_machine.Terminal_state _ -> "terminal_state"
      | Keeper_state_machine.Invalid_transition _ -> "invalid_transition"
      | Keeper_state_machine.Precondition_violation _ -> "precondition_violation"
    in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string DispatchEventFailures)
      ~labels:[ "keeper", name; "reason", reason_label ]
      ();
    let error_str = Keeper_state_machine.transition_error_to_string e in
    Log.Keeper.emit
      Log.Warn
      ~category:Log.Fsm
      ~details:
        (`Assoc
          [ "event", `String (Keeper_state_machine.event_to_string event)
          ; "error", `String error_str
          ])
      (Printf.sprintf "%s: dispatch_event failed: %s" name error_str)
;;

let dispatch_event_unit ~base_path name event =
  dispatch_result_and_log name event (dispatch_event ~base_path name event)
;;

let dispatch_event_exact_unit (entry : registry_entry) event =
  dispatch_result_and_log entry.name event (dispatch_event_exact entry event)
;;

let prepare_fiber_launch ~base_path name =
  (match get ~base_path name with
   | Some entry ->
     (* tla-lint: allow-mutation: fiber signal — initialise per-fiber Atomic flags before keeper launch *)
     Atomic.set entry.fiber_stop false;
     Atomic.set entry.fiber_wakeup false;
     if Atomic.exchange entry.cadence_sleeping false then
       Dashboard_observation_commit.written ~base_path:entry.base_path ~scope:`Workspace `Telemetry;
     Atomic.set entry.waiting_for_inference false
   | None ->
     (* P3 cleanup: previously this was a silent no-op when the
          keeper was not yet registered.  The dispatch_event call
          below still fires even in this case, which can leave a
          Fiber_started event with no corresponding atomic-flag
          reset.  Log so the race is at least visible — caller
          (server_runtime_bootstrap.ml) is responsible for ensuring
          register_with_state has happened before this point. *)
     Log.Keeper.emit
       Log.Warn
       ~category:Log.Fsm
       ~details:(`Assoc [ "keeper", `String name; "base_path", `String base_path ])
       (Printf.sprintf
          "registry: prepare_fiber_launch name=%s base_path=%s: entry not registered, \
           skipping flag reset"
          name
          base_path));
  dispatch_event ~base_path name Keeper_state_machine.Fiber_started
;;

let prepare_fiber_launch_for_lifecycle token (entry : registry_entry) =
  Atomic.set entry.fiber_stop false;
  Atomic.set entry.fiber_wakeup false;
  if Atomic.exchange entry.cadence_sleeping false then
    Dashboard_observation_commit.written ~base_path:entry.base_path ~scope:`Workspace `Telemetry;
  Atomic.set entry.waiting_for_inference false;
  dispatch_event_exact_for_lifecycle token entry Keeper_state_machine.Fiber_started
;;

let get_phase ~base_path name =
  match get ~base_path name with
  | Some entry -> Some entry.phase
  | None -> None
;;

(* Event-queue access (enqueue_event / event_queue_snapshot / dequeue_event /
   drain_board_events) moved to Keeper_registry_event_queue. *)

module For_testing = struct
  let unsafe_put_entry = unsafe_put_entry
  let finish_unregistration_cleanup = finish_unregistration_cleanup
  let register = register
  let unregister = unregister
  let clear = clear
  let unregistered_base_path = ""
  let record_restart = record_restart
  let set_started_at_for_test = set_started_at_for_test
  let crash_log_of = crash_log_of
  let restore_supervisor_state = restore_supervisor_state
end
