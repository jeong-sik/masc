let record_tick_outcome outcome =
  Otel_metric_store.inc_counter
    Otel_metric_store.metric_schedule_runner_tick_outcomes
    ~labels:[ "outcome", outcome ]
    ()
;;

let log_schedule_dispatch (dispatch : Schedule_runner.dispatch_result) =
  let occurrence_id =
    Schedule_occurrence_id.to_string dispatch.occurrence_id
  in
  let status = Schedule_runner.dispatch_status_to_string dispatch.status in
  match dispatch.error with
  | None ->
    Log.Server.info
      "schedule_runner: occurrence=%s schedule_id=%s dispatch=%s"
      occurrence_id
      dispatch.schedule_id
      status
  | Some error ->
    Log.Server.warn
      "schedule_runner: occurrence=%s schedule_id=%s dispatch=%s error=%s"
      occurrence_id
      dispatch.schedule_id
      status
      error
;;

let log_schedule_hold_started ({ signal; reason } : Schedule_runner.held) =
  match reason with
  | Schedule_runner.Waiting_until until ->
    Log.Server.info
      "schedule_runner: occurrence=%s schedule_id=%s held until %.3f"
      (Schedule_occurrence_id.to_string signal.occurrence_id) signal.schedule_id until
  | Schedule_runner.Previous_occurrence_unconsumed ->
    Log.Server.info
      "schedule_runner: occurrence=%s schedule_id=%s held: its target has not \
       consumed the previous occurrence yet"
      (Schedule_occurrence_id.to_string signal.occurrence_id)
      signal.schedule_id
  | Schedule_runner.Consumption_unavailable source ->
    Log.Server.warn
      "schedule_runner: occurrence=%s schedule_id=%s awaiting consumption evidence from %s"
      (Schedule_occurrence_id.to_string signal.occurrence_id) signal.schedule_id
      (Schedule_runner.consumption_source_to_string source)
  | Schedule_runner.Target_intake_fenced { target; fence_owner } ->
    Log.Server.info
      "schedule_runner: occurrence=%s schedule_id=%s held: target keeper=%s \
       refuses intake while operation=%s holds its shutdown fence"
      (Schedule_occurrence_id.to_string signal.occurrence_id)
      signal.schedule_id
      target
      fence_owner
  | Schedule_runner.Target_not_started { target; wait } ->
    let line =
      Printf.sprintf
        "schedule_runner: occurrence=%s schedule_id=%s held: target=%s has not started it wait=%s"
        (Schedule_occurrence_id.to_string signal.occurrence_id)
        signal.schedule_id
        target
        (Schedule_runner.start_wait_to_string wait)
    in
    (match wait with
     (* Every occurrence handed to a worker passes its queue. *)
     | Schedule_runner.In_queue -> Log.Server.debug "%s" line
     | Schedule_runner.Target_unread | Schedule_runner.No_worker -> Log.Server.info "%s" line)
;;

let wake_enqueue_counts_of_dispatches dispatches =
  let module Consumers = Server_schedule_consumers in
  let bump_wake_failed
        (counts : Schedule_runner_status.wake_enqueue_counts)
    =
    { counts with wake_failed = counts.wake_failed + 1 }
  in
  let bump_wake_enqueued
        (counts : Schedule_runner_status.wake_enqueue_counts)
    =
    { counts with wake_enqueued = counts.wake_enqueued + 1 }
  in
  List.fold_left
    (fun counts (dispatch : Schedule_runner.dispatch_result) ->
       match dispatch.detail with
       | None -> counts
       | Some detail ->
         (match Consumers.dispatch_receipt_of_detail detail with
          | Error _
          | Ok
              ( Consumers.Lane_act_handed_over _
              | Consumers.Keeper_receipt_delivered _
              | Consumers.Patchbay_tick_emitted _ ) -> counts
          | Ok
              (Consumers.Keeper_wake_enqueued
                  { occurrence_status =
                    ( Consumers.Keeper_wake_already_acked
                    | Consumers.Keeper_wake_already_cancelled )
                ; _
                }) ->
            counts
          | Ok
              (Consumers.Keeper_wake_enqueued
                { occurrence_status = Consumers.Keeper_wake_awaiting_ack
                ; reaction_ledger_status
                ; _
                }) ->
            let counts = bump_wake_enqueued counts in
            (match reaction_ledger_status with
             | Some (Consumers.Keeper_wake_reaction_ledger_record_failed _) ->
               bump_wake_failed counts
             | None | Some Consumers.Keeper_wake_reaction_ledger_recorded ->
               counts)))
    Schedule_runner_status.empty_wake_enqueue_counts
    dispatches
;;

(* One tick of the schedule runner, from its start to the record of its outcome.
   It catches its own failures so a corrupt schedule row or a transient write
   error cannot cancel the loop. The schedule list reports what the last
   successful tick held (#38411), so a tick that changed that is announced once
   it is on record. *)
type active =
  { held : Schedule_runner.held list
  ; pending_settlements : Schedule_runner.pending_settlement list
  }

type state = Startup_pending | Active of active

let initial_state = Startup_pending

let run_tick ~clock (config : Workspace.config) ~state =
  let started_at = clock () in
  let reported_holds () =
    match (Schedule_runner_status.snapshot ()).last_success with
    | None | Some { held = []; _ } -> None
    | Some { held; held_at; _ } -> Some (held_at, held)
  in
  let holds_before = reported_holds () in
  let last_observed_at = ref started_at in
  let observe_clock () =
    let observed = clock () in
    last_observed_at := observed;
    observed
  in
  Schedule_runner_status.record_tick_started ~now:started_at;
  let next_state = ref state in
  (* Keep the accepted immutable progress before any fallible observation or
     owner effect. A telemetry failure must not discard a returned intent. *)
  let report_crash exn =
    Schedule_runner_status.record_tick_crash ~started_at
      ~finished_at:!last_observed_at (Printexc.to_string exn);
    Cancel_safe.protect ~on_exn:(fun _ -> ()) (fun () ->
      record_tick_outcome "crash";
      Log.Server.warn "schedule_runner: tick crashed: %s" (Printexc.to_string exn))
  in
  let run_active (previous : active) =
    match
      Schedule_runner.tick
        ~consumer:Server_schedule_consumers.consumer
        ~clock:observe_clock
        ~pending_settlements:previous.pending_settlements
        config ~now:started_at
        ~retention_days:
          (Env_config_runtime_services.Maintenance.terminal_schedule_retention_days ())
    with
    | Ok result ->
      next_state := Active
        { held = result.held; pending_settlements = result.pending_settlements };
      Lane_addon_action_dispatch.resume_scheduled_acts ~config;
      Schedule_runner_status.record_settlement_progress
        ~pending_settlements:result.pending_settlements
        ~settlement_errors:result.settlement_errors;
      let finished_at = observe_clock () in
      let wake_enqueue_counts = wake_enqueue_counts_of_dispatches result.dispatches in
      List.iter log_schedule_dispatch result.dispatches;
      List.iter (fun error ->
        Log.Server.warn "schedule_runner: settlement pending: %s"
          (Schedule_runner.settlement_error_to_string error)) result.settlement_errors;
      let newly_held = Schedule_runner.newly_held ~previous:previous.held result.held in
      List.iter log_schedule_hold_started newly_held;
      Server_schedule_consumers.resume_fenced_owners config ~newly_held result.held;
      if result.dispatches <> []
      then Log.Server.info
        "schedule_runner: due_changed=%d dispatched=%d pending_settlements=%d"
        result.due_changed (List.length result.dispatches)
        (List.length result.pending_settlements)
      else Log.Server.debug
        "schedule_runner: idle due_changed=%d held=%d pending_settlements=%d"
        result.due_changed (List.length result.held) (List.length result.pending_settlements);
      record_tick_outcome "ok";
      Schedule_runner_status.record_tick_ok ~wake_enqueue_counts
        ~started_at ~finished_at result;
      if reported_holds () <> holds_before
      then Server_schedule_invalidation.announce ~base_path:config.base_path
    | Error failure ->
      next_state := Active { previous with
        pending_settlements = failure.pending_settlements };
      Schedule_runner_status.record_settlement_progress
        ~pending_settlements:failure.pending_settlements
        ~settlement_errors:failure.settlement_errors;
      let finished_at = observe_clock () in
      let error = Schedule_runner.tick_failure_to_string failure in
      let outcome, record = match failure.error with
        | Schedule_runner.Tick_raised _ ->
          "crash", Schedule_runner_status.record_tick_crash
        | Schedule_runner.Service_error _ ->
          "error", Schedule_runner_status.record_tick_error in
      record_tick_outcome outcome;
      Log.Server.warn "schedule_runner: tick %s: %s" outcome error;
      record ~started_at ~finished_at error
  in
  (try
     let active = match state with
       | Active previous -> Some previous
       | Startup_pending ->
         match Schedule_store.recover_running_on_startup config ~now:started_at with
         | Ok (_, recovered) ->
           let previous = { held = []; pending_settlements = [] } in
           next_state := Active previous;
           if recovered > 0 then Log.Server.warn
             "schedule_runner: recovered %d interrupted running schedule(s)" recovered;
           Some previous
         | Error err ->
           let error = "startup recovery failed: " ^ Schedule_store.store_error_to_string err in
           let finished_at = observe_clock () in
           record_tick_outcome "error";
           Log.Server.warn "schedule_runner: %s" error;
           Schedule_runner_status.record_tick_error ~started_at ~finished_at error;
           None
     in
     match active with None -> () | Some previous -> run_active previous
   with
   | Eio.Cancel.Cancelled _ as exn -> raise exn
   | exn -> report_crash exn);
  !next_state
;;

let start ~sw ~clock ~config =
  Server_bootstrap_loops_fiber.fork_logged_fiber
    ~sw
    ~on_error:(Server_bootstrap_loops_fiber.log_server_fiber_crash "schedule_runner")
    (fun () ->
      let rec loop state =
        let state = run_tick ~clock:Time_compat.now config ~state in
        Eio.Time.sleep clock (Server_schedule_runner_policy.interval_sec_live ());
        loop state
      in
      loop initial_state)
;;
