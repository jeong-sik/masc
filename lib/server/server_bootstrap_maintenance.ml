(* Server_bootstrap_maintenance — background maintenance loops
   (GC, session purge, state machine housekeeping).
   Extracted from server_bootstrap_loops.ml during godfile decomposition. *)

(* How often the loop below wakes: transition-outbox projection, mention
   reconciliation, SSE and session eviction, retention pruning.

   A constant rather than MASC_JANITOR_INTERVAL_SEC, which this replaces. The
   variable named a concept masc no longer has -- the goal and approval
   janitors are gone, and there is no janitor Keeper -- and nothing set it:
   not runtime.toml, not the deployed environment, not a script. A knob
   nobody turns, named after something that does not exist, is read once at
   boot to produce the number written here. *)
let maintenance_tick_sec = 60.0

let fork_logged_fiber = Server_bootstrap_loops_fiber.fork_logged_fiber
let log_server_fiber_crash =
  Server_bootstrap_loops_fiber.log_server_fiber_crash

let start_otel_exporter_background ~sw setup =
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "otel_exporter_setup")
    setup
;;

module Otel_for_testing = struct
  let start_exporter_background = start_otel_exporter_background
end

let record_schedule_runner_tick_outcome outcome =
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
  | Schedule_runner.Target_intake_fenced { target; fence_owner } ->
    Log.Server.info
      "schedule_runner: occurrence=%s schedule_id=%s held: target keeper=%s \
       refuses intake while operation=%s holds its shutdown fence"
      (Schedule_occurrence_id.to_string signal.occurrence_id)
      signal.schedule_id
      target
      fence_owner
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
   error cannot cancel the loop. Once the outcome is on record the cached fleet
   schedule list is dropped, and the change is announced if a reader may now
   read something else: the page reports the runner's status and holds, and
   would otherwise keep the previous tick's for up to its cache lifetime
   (#38411). *)
type active_schedule_runner =
  { held : Schedule_runner.held list
  ; pending_settlements : Schedule_runner.pending_settlement list
  }

type schedule_runner_state = Startup_pending | Active of active_schedule_runner

let initial_schedule_runner_state = Startup_pending

let run_schedule_runner_tick ~clock (config : Workspace.config) ~state =
  let started_at = clock () in
  (* What the list said of the runner before this tick, so a tick that left
     it the same is not announced. A list read while the tick ran says
     [running], and a reader answering an announcement made meanwhile (a
     store write of this tick, say) read it then, so such a tick is announced
     too. The cache is dropped after every tick: a read while it ran may have
     cached [running]. *)
  let runner_view () =
    Server_dashboard_schedule_projection.runner_page_view ~now:(clock ())
      (Schedule_runner_status.snapshot ())
  in
  let view_before = runner_view () in
  let announced_before = Server_schedule_invalidation.notices () in
  let announce_if_changed () =
    if Yojson.Safe.equal view_before (runner_view ())
       && Server_schedule_invalidation.notices () = announced_before
    then Server_dashboard_http_core_cache.invalidate_scheduled_automation
        ~base_path:config.base_path
    else Server_schedule_invalidation.announce ~base_path:config.base_path
  in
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
      record_schedule_runner_tick_outcome "crash";
      Log.Server.warn "schedule_runner: tick crashed: %s" (Printexc.to_string exn))
  in
  let run_active (previous : active_schedule_runner) =
    match
      Schedule_runner.tick
        ~consumer:Server_schedule_consumers.consumer
        ~clock:observe_clock
        ~pending_settlements:previous.pending_settlements
        config ~now:started_at
        ~retention_days:
          (Runtime_params.get Runtime_settings.schedule_terminal_retention_days)
    with
    | Ok result ->
      next_state := Active
        { held = result.held; pending_settlements = result.pending_settlements };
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
      if result.Schedule_runner.emitted <> []
         || result.rescheduled > 0 || result.dispatches <> []
      then Log.Server.info
        "schedule_runner: due_changed=%d emitted=%d rescheduled=%d dispatched=%d pending_settlements=%d"
        result.due_changed (List.length result.emitted) result.rescheduled
        (List.length result.dispatches) (List.length result.pending_settlements)
      else Log.Server.debug
        "schedule_runner: idle due_changed=%d held=%d pending_settlements=%d"
        result.due_changed (List.length result.held) (List.length result.pending_settlements);
      record_schedule_runner_tick_outcome "ok";
      Schedule_runner_status.record_tick_ok ~wake_enqueue_counts
        ~started_at ~finished_at result;
      announce_if_changed ()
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
        | Schedule_runner.Service_error _ | Schedule_runner.Signal_store_error _ ->
          "error", Schedule_runner_status.record_tick_error in
      record_schedule_runner_tick_outcome outcome;
      Log.Server.warn "schedule_runner: tick %s: %s" outcome error;
      record ~started_at ~finished_at error;
      announce_if_changed ()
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
           record_schedule_runner_tick_outcome "error";
           Log.Server.warn "schedule_runner: %s" error;
           Schedule_runner_status.record_tick_error ~started_at ~finished_at error;
           announce_if_changed ();
           None
     in
     match active with None -> () | Some previous -> run_active previous
   with
   | Eio.Cancel.Cancelled _ as exn -> raise exn
   | exn ->
     report_crash exn;
     (* The announcement is an observation effect too. The crash is already
        on record; a second observation failure cannot erase captured
        progress. *)
     Cancel_safe.protect ~on_exn:(fun _ -> ()) (fun () ->
       announce_if_changed ()));
  !next_state
;;

let latest_keeper_msg_recovery = Atomic.make None

(* One archive-first task-only GC pass on the 24h maintenance cadence
   (audit 2026-10-07 F-06 / D6-11). Terminal tasks older than the retention
   window move to tasks-archive.json; the window is a preservation policy,
   not a wall-clock kill — non-terminal tasks are never archived and the
   archive holds the task before the backlog commit drops it, so a verdict
   or release obligation on a live task cannot be stranded by this pass.
   Task-only: old workspace messages and backend pubsub keep their own
   retention and are never touched here. A failure here is logged and never
   cancels the cleanup loop. *)
let run_periodic_task_gc config ~days =
  try
    let _, summary = Workspace.archive_terminal_tasks config ~days () in
    Log.Server.info "periodic task gc: retention=%dd: %s" days summary
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Server.error "periodic task gc failed: %s" (Printexc.to_string exn)

let latest_keeper_msg_recovery_observation () =
  Atomic.get latest_keeper_msg_recovery
;;

let recover_keeper_config_journal_on_startup ~base_path =
  let recover () =
    Keeper_config_journal.recover_interrupted ~base_path
      ~manifest_restore:(fun path before ->
        match before with
        | Keeper_config_journal.Manifest_absent ->
          Keeper_config_journal.remove_durable ~path
        | Keeper_config_journal.Manifest_bytes bytes ->
          Fs_compat.save_file_atomic_strict_staged path bytes
          |> Result.map_error Fs_compat.atomic_replace_failure_to_string)
      ~runtime_restore:(fun path image ->
        match image with
        | Keeper_config_journal.Runtime_bytes source_text ->
          Fs_compat.write_file_atomic_strict_staged path
            ~write:(fun channel ->
              Unix.fchmod (Unix.descr_of_out_channel channel) 0o600;
              output_string channel source_text)
          |> Result.map_error Fs_compat.atomic_replace_failure_to_string
        | Keeper_config_journal.Runtime_absent ->
          Keeper_config_journal.remove_durable ~path)
  in
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let failed detail : Keeper_config_journal.report =
    { outcome = Recovery_failed { detail; notes = [] }
    ; journal_path = Keeper_config_journal.journal_path_for_base_path ~base_path
    ; record = None }
  in
  let report =
    match Keeper_config_journal.load
            ~journal_path:(Keeper_config_journal.journal_path_for_base_path ~base_path) with
    | Ok None ->
      { Keeper_config_journal.outcome = No_journal
      ; journal_path = Keeper_config_journal.journal_path_for_base_path ~base_path
      ; record = None }
    | Error detail ->
      { Keeper_config_journal.outcome = Journal_corrupt detail
      ; journal_path = Keeper_config_journal.journal_path_for_base_path ~base_path
      ; record = None }
    | Ok (Some _) ->
    try
      Fs_compat.mkdir_p (Filename.dirname runtime_path);
      match File_lock_eio.with_durable_lock_observed
              ~lock_path:(runtime_path ^ ".lock") recover with
      | File_lock_eio.Lock_not_acquired error ->
        failed (File_lock_eio.durable_lock_error_to_string error)
      | File_lock_eio.Body_completed { value; release_error = None } -> value
      | File_lock_eio.Body_completed { value; release_error = Some error } ->
        { value with outcome = Recovery_failed
            { detail = File_lock_eio.durable_lock_error_to_string error; notes = [] } }
    with
    | Sys_error detail -> failed detail
    | Unix.Unix_error (error, action, path) ->
      failed (Printf.sprintf "%s %s: %s" action path (Unix.error_message error))
  in
  (match report.outcome with
   | Keeper_config_journal.No_journal -> ()
   | Keeper_config_journal.Recovered_rolled_back _ ->
     Log.Server.info "keeper_config_journal: startup recovery rolled back an interrupted config write (journal cleared)"
   | Keeper_config_journal.Journal_corrupt detail ->
     Log.Server.warn "keeper_config_journal: startup recovery found an unreadable journal (%s); leaving it in place for diagnosis"
       detail
   | Keeper_config_journal.Recovery_failed { detail; notes } ->
     Log.Server.warn "keeper_config_journal: startup recovery could not converge (%s; %s); journal preserved for retry"
       detail
       (String.concat "; " notes));
  report
;;

type fresh_config_root =
  | Seeded
  | Refilled

let with_initial_configuration ~base_path ~fresh_root initialize =
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let config_root = Filename.dirname runtime_config_path in
  (* Directory creation is atomic. No configuration bytes are read or seeded
     before journal admission; a concurrent creator is an existing root. *)
  Fs_compat.mkdir_p (Filename.dirname config_root);
  let created =
    try Unix.mkdir config_root 0o755; true with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> false in
  Runtime.with_config_lock ~runtime_config_path (fun () ->
    if created then
      (match fresh_root with
       | Seeded ->
         Server_runtime_config_root_bootstrap.bootstrap_initial_config_root ~base_path ~created
       | Refilled ->
         Server_runtime_config_root_bootstrap.bootstrap_base_path_config_root ~base_path);
    Ok (initialize ~runtime_config_path))
;;

let recover_keeper_msg_requests_on_startup ~base_path =
  (* Before recovery: recovery settles the records this reads as lost. *)
  Keeper_execute_background.deliver_unfinished_runs ~base_path;
  let report = Keeper_msg_async.recover_lost_disk_records ~base_path () in
  Atomic.set latest_keeper_msg_recovery (Some report);
  if
    report.lost > 0
    || report.finalized > 0
    || report.cleaned > 0
    || report.unreadable > 0
    || report.failed > 0
    || report.staging_files_deleted > 0
    || report.staging_files_preserved > 0
  then
    Log.Server.info
      "keeper_msg_async: startup recovery lost=%d finalized=%d cleaned=%d unreadable=%d failed=%d staging_inspected=%d staging_deleted=%d staging_preserved=%d"
      report.lost
      report.finalized
      report.cleaned
      report.unreadable
      report.failed
      report.staging_files_inspected
      report.staging_files_deleted
      report.staging_files_preserved;
  report
;;

(* A3-2b: which host maintenance loops start under each account shape. The
   volume reclaim and the sandbox GC report only touch the workspace base_path
   and its own durable metadata, so they start on both shapes; the Keeper build
   maintenance reclaims per-Keeper build output and stays single-account. *)
let host_maintenance_loops ~multi_account =
  if multi_account
  then [ `Volume_reclaim; `Sandbox_gc_report ]
  else [ `Keeper_build; `Volume_reclaim; `Sandbox_gc_report ]
;;

let start_background_maintenance ~sw ~clock ~env (state : Mcp_server.server_state) =
  let config = Mcp_server.workspace_config state in
  Server_dashboard_snapshot_sources.install ~state ~sw ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~on_shell_published:(fun ~scope ~shell ~shell_light ->
      Server_dashboard_http_execution_surfaces.publish_shell_cache_success
        ~state ~scope ~light:false shell;
      Server_dashboard_http_execution_surfaces.publish_shell_cache_success
        ~state ~scope ~light:true shell_light);
  (* A3-2b (docs/design/multi-account-host-maintenance.md section 3): the two
     workspace/process scoped loops start on every host shape. The Keeper build
     maintenance stays single-account, because it reclaims per-Keeper build
     output and a multi-account host must not walk another person's home. *)
  List.iter
    (function
      | `Keeper_build -> Server_keeper_build_maintenance.start ~sw ~clock ~config
      | `Volume_reclaim -> Server_keeper_volume_maintenance.start ~sw ~clock ~config
      | `Sandbox_gc_report -> Server_sandbox_volume_gc_report.start ~sw ~clock ~config)
    (host_maintenance_loops
       ~multi_account:(Runtime_account_access.is_multi_account ()));
  Server_tool_blob_sweep.start ~sw ~clock ~config;
  (* A restart empties the usage table; the reports are still on disk. A
     store that cannot be read leaves the table empty and does not stop the
     start. *)
  (let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
   let scopes =
     Runtime_instance.distinct_quota_scopes
       (Option.to_list snapshot.Runtime.rs_default_runtime @ snapshot.Runtime.rs_runtimes)
   in
   match Server_provider_usage_history.restore config ~now:(Time_compat.now ()) ~scopes with
   | Ok () -> ()
   | Error detail ->
     Log.Server.warn "provider usage reports were not read back at start: %s" detail);
  Server_provider_usage_history.install config;
  Lane_addon_runtime.register_skill_export_handler
    Server_skill_snapshot_runtime.publish_lane_skills;
  Server_lane_addon_sampling.register ~config ~net:env#net;
  Lane_addon_runtime.register_exact_runner
    ~authorize_request:(Server_lane_addon_exact.authorize_request ~base_path:config.base_path)
    (Server_lane_addon_exact.runner ~base_path:config.base_path);
  Lane_addon_runtime.register_web_search_runner Tool_misc_web_search.addon_search_runner;
  Lane_addon_runtime.register_github_reader
    (Server_repository_pulls.lane_addon_github ~now:Time_compat.now
       ~http_post:Server_repository_pulls.default_http_post ~config);
  (* The engine owns the BasePath lease and switch. Register before
     recovering webhook deliveries. No journal for an unused workspace.
     A prior journal still needs recovery after its Keepers stop forking. *)
  (* Built once: a start that fails is tried again on every tick. *)
  let fork_channel = Server_keeper_fork_channel.channel ~sw ~clock ~base_path:config.Workspace.base_path in
  let reconcile_forks () =
    let base_path = config.Workspace.base_path in
    let failed why = Log.Server.warn "keeper fork supervisor unavailable: %s" why in
    match Keeper_fork_workspace.find ~base_path with
    | Some runner -> Keeper_fork_runner.pulse runner
    | None ->
      let start () =
        let panel = Server_keeper_fork_radio.panel ~sw ~config in
        (* The root stays fixed for this engine. Reinstalling the same
           workspace still rotates its observer generation. Capture the
           generation at invalidation, never when draining queued events. *)
        let instance () =
          let current = Mcp_server.workspace_scope state in
          if String.equal current.config.base_path base_path
          then Some (Server_observer_scope.instance_id current) else None in
        match Keeper_fork_service.start ~sw ~base_path ~instance ~panel ~channel:fork_channel with
        | Ok _ -> ()
        | Error why -> failed why in
      let directory = Common.masc_dir_from_base_path ~base_path in
      match Systhread_host.run ~label:"keeper-fork-presence"
              (fun () -> Keeper_fork_store.exists ~directory) with
      | Error error -> failed (Keeper_fork_store.describe error)
      | Ok true -> start ()
      | Ok false ->
        (* A workspace without an operator Keeper that can fork gets no journal. *)
        let can_fork (entry : Keeper_registry.registry_entry) =
          Keeper_fork_access.can_fork ~keeper:entry.meta.name in
        if List.exists can_fork (Keeper_registry.all ~base_path ()) then start ()
  in
  (* A group's runs are part of Query.patchbay, so a change to them is
     announced as a patchbay change. *)
  let start_check_runs () =
    match
      Keeper_check_run_service.boot ~base_path:config.Workspace.base_path
        ~on_change:(fun () -> Workspace_dataset_event.announce Workspace_dataset_event.Patchbay)
        ~publish_end:(Patchbay_runtime.publish_check_end ~config)
    with
    | Ok (_ : Keeper_check_run_service.t) -> ()
    | Error `Already_installed -> Log.Server.warn "check run service was already installed"
  in
  (* A patch walk's base outlives its run only when the server stopped in
     the middle of it; no walk of this server has started yet. *)
  let sweep_patch_walks () =
    match Keeper_patch_walk_run.sweep ~base_path:config.Workspace.base_path with
    | Ok () -> ()
    | Error why -> Log.Server.warn "patch walk bases left from a previous server: %s" why
  in
  Server_bootstrap_loops_fiber.run_steps
    ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "startup")
    [ "keeper_forks", reconcile_forks
    ; "check_runs", start_check_runs
    ; "patch_walk_runs", sweep_patch_walks
    ];
  Lane_addon_runtime.start_configuration_service ~config ~sw ~clock;
  Lane_addon_runtime.start_fleet_service ~config ~sw ~clock;
  (* A receipt left open by the previous server names a request no worker of
     this server holds, so it is settled once here and never sent again. *)
  Eio.Fiber.fork ~sw (fun () -> Patchbay_runtime.recover_addon_acts ~config);
  (* A deliberation the previous server was running is not run again: its
     cable's out.degraded is published here. *)
  Eio.Fiber.fork ~sw (fun () -> Patchbay_runtime.recover_fusion_runs ~config);
  (* A group check that ended before the previous server could wake its Keeper
     or route its event is told and routed here. One it was running is read
     back as interrupted, and its folder on the checker box is removed in the
     background, since a box may be slow or gone. *)
  Option.iter
    (fun service ->
       Eio.Fiber.fork ~sw (fun () ->
         Server_bootstrap_loops_fiber.run_steps
           ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "startup")
           [ "check_run_notices", (fun () -> Keeper_check_run_service.settle_owed service)
           ; "check_run_sweep", (fun () -> Keeper_check_run_service.sweep service)
           ]))
    (Keeper_check_run_service.global ());
  (* A patch walk the previous server was running runs again, unless its
     answer was stored; a result it had not sent is sent. The run bases it
     left are gone by now ([sweep_patch_walks]). *)
  Eio.Fiber.fork ~sw (fun () -> Patchbay_runtime.recover_walks ~config);
  (* A Task move or a webhook delivery the previous server committed and did
     not route is routed here. *)
  Patchbay_runtime.recover_sources ~config;
  (* Goal ledger rows ring goal:<id> jacks. The producer reads now, after
     every ledger write, and after each maintenance pass over the Goal
     outbox (stages RFC section 7.3). *)
  let goal_producer = Patchbay_goal_producer.start ~sw ~config in
  Shutdown_hooks.register_lane_addon_shutdown (fun () ->
    match Lane_addon_runtime.detach_native_for_shutdown ~config with
    | Error message ->
      Log.Server.warn "[Shutdown] LANE: native instances were not detached: %s" message
    | Ok [] -> Log.Server.info "[Shutdown] LANE: no native instance to detach"
    | Ok detached ->
      List.iter
        (fun (d : Lane_addon_runtime.Shutdown_detach.t) ->
          match d.settlement with
          | Ok () ->
            Log.Server.info "[Shutdown] LANE: %s (%s) detached (%.2fs)"
              d.instance_id d.package_id d.elapsed_s
          | Error reason ->
            Log.Server.warn "[Shutdown] LANE: %s (%s) did not detach (%.2fs): %s"
              d.instance_id d.package_id d.elapsed_s reason)
        detached);
  (* Exclusive startup ownership: before any new server request can submit a
     worker, settle disk-only nonterminal rows left by the prior process.  Poll
     and cancel deliberately cannot infer process death, so this bootstrap
     boundary is the sole production authority for that transition. *)
  ignore
    (recover_keeper_msg_requests_on_startup ~base_path:config.base_path
      : Keeper_msg_async.recovery_report);
  (* Dated-JSONL count cache: restore, keep, and hand back the per-file
     (path, boundary, count) table that makes [count_entries] incremental.

     It was process-memory only, so every restart re-counted every retained
     line of every dated store. Measured 2026-08-29: masc bootstrapped 24
     times that day, and 23 of the 28 telemetry_summary "heavy refresh"
     warnings landed within five minutes of a bootstrap -- worst 225.70s and
     5,704MB, reading tool_calls 1.1GB + agent-core-events 935MB +
     trajectories 654MB.

     The file is a cache, not a fact: every restored entry is still checked
     against its file's current size before use, so a stale, truncated, or
     absent cache costs exactly what a cold start costs today. The periodic
     save exists because a crash is a restart too, and the whole point is the
     restart path. *)
  let count_cache_path =
    Filename.concat (Workspace.masc_dir config) Dated_jsonl.count_cache_filename
  in
  (match Dated_jsonl.load_count_cache ~path:count_cache_path with
   | Ok 0 -> ()
   | Ok rows ->
     Log.Server.info "dated-jsonl count cache restored: rows=%d" rows
   | Error detail ->
     Log.Server.warn
       "dated-jsonl count cache load failed (counting from scratch): %s"
       detail);
  (* The trajectories store has its own incremental table with the same
     restart problem: 654MB re-read on every boot, and telemetry_summary's
     first call after one was the heavy call every time. Same contract as
     the count cache above -- rows are re-validated against file size on
     use, so a missing or stale file costs a cold read and nothing else. *)
  let trajectory_cache_path =
    Filename.concat
      (Workspace.masc_dir config)
      Telemetry_unified.trajectory_summary_cache_filename
  in
  (match
     Telemetry_unified.load_trajectory_summary_cache ~path:trajectory_cache_path
   with
   | Ok 0 -> ()
   | Ok rows ->
     Log.Server.info "trajectory summary cache restored: rows=%d" rows
   | Error detail ->
     Log.Server.warn
       "trajectory summary cache load failed (reading from scratch): %s"
       detail);
  let save_count_cache () =
    (match Dated_jsonl.save_count_cache ~path:count_cache_path with
     | Ok () -> ()
     | Error detail ->
       Log.Server.warn "dated-jsonl count cache save failed: %s" detail);
    match
      Telemetry_unified.save_trajectory_summary_cache ~path:trajectory_cache_path
    with
    | Ok () -> ()
    | Error detail ->
      Log.Server.warn "trajectory summary cache save failed: %s" detail
  in
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "dated_jsonl_count_cache")
    (fun () ->
      let interval_sec = 300.0 in
      let rec tick () =
        Eio.Time.sleep clock interval_sec;
        save_count_cache ();
        tick ()
      in
      tick ());
  Shutdown.register ~name:"dated_jsonl_count_cache" ~priority:30 save_count_cache;
  (* Provider usage windows are otherwise heard only during a turn, so an
     account that is spent, and therefore not picked, stays "no report since
     server start" and never says when it resets. One read per account, at
     start and after catalogue publication, without a model turn; an HTTP
     account whose provider declares usage-read.refresh-s repeats on that period. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "provider_usage_read")
    (fun () ->
      Runtime_provider_usage_read.watch_declared
        ~mgr:(Posix_spawn_process_mgr.foreground_mgr ~clock
          ~grace_seconds:Process_eio.child_exit_grace_seconds)
        ~net:env#net
        ~clock
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / config.base_path));
  (* Metrics flush fiber: drains write queue every 500ms, batches file appends.
     Replaces the old mutex + synchronous file I/O pattern. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "metrics_flush")
    (fun () -> Metrics_store_eio.start_flush_fiber ~clock);
  Shutdown.register ~name:"metrics_flush" ~priority:30 Metrics_store_eio.flush_pending;
  (* Host FD observation poller. It records sysmon WARN/CRIT signals through
     [Keeper_fd_pressure.engage_external] for health telemetry and never changes
     Keeper scheduling. *)
  Host_fd_pressure_poller.start
    ~sw
    ~clock
    ~base_path:(Mcp_server.workspace_config state).base_path;
  (* Free space has no change notification, so one fiber per workspace
     measures it and tells the readers when what they show would change. *)
  Host_disk_observer.install ~state ~sw ~clock;
  (* A group member's lamp moves with its registry entry and event queue,
     which routing does not announce, so one worker per workspace watches
     the inputs that report them. *)
  Patchbay_lamp_watch.install ~state ~sw ~clock;
  (* A turn that takes a cable's row commits only the Keeper's queue, so one
     worker per workspace tells the patchbay when such a row is gone. *)
  Patchbay_cable_line_watch.install ~state ~sw ~clock;
  (* Open pull requests of the registered GitHub repositories, read
     with the server's declared token file and held in memory only. *)
  Server_repository_pulls.start
    ~sw
    ~clock
    ~config:(Mcp_server.workspace_config state);
  (* Restore retained tool metrics before installing the live observer. This
     order prevents startup hydration from overwriting a call that completed
     concurrently. A failed read leaves the current snapshot unchanged and is
     visible to operators; persistence remains best-effort. *)
  let tool_metrics_base_path =
    (Mcp_server.workspace_config state).base_path
  in
  (try
     match
       Tool_metrics_persist.hydrate
         ~base_path:tool_metrics_base_path
         ~retention_days:(Env_config_runtime_services.Maintenance.jsonl_retention_days ())
     with
     | Ok report ->
       Log.Metrics.info
         "tool_metrics_persist: hydrated %d record(s), pruned=%d record(s)"
         report.loaded_records
         report.pruned_records
     | Error error ->
       Log.Metrics.warn
         "tool_metrics_persist: startup hydration failed: %s"
         error
   with
   | Eio.Cancel.Cancelled _ as exn -> raise exn
   | exn ->
     Log.Metrics.warn
       "tool_metrics_persist: startup hydration crashed: %s"
       (Printexc.to_string exn));
  (* The shared dispatch observer is the canonical write path for persisted
     tool metrics so keeper-internal calls are counted exactly once. *)
  Tool_dispatch.register_dispatch_observer (fun outcome result ->
    match outcome, result with
    | Dispatch_outcome.Handled, Some r ->
      Tool_metrics.record r;
      Tool_metrics_persist.enqueue
        ~base_path:tool_metrics_base_path
        ?caller:(Dispatch_caller.current_keeper ())
        r
    | (Dispatch_outcome.Handled, None) | (Dispatch_outcome.No_handler, _) -> ());
  (* Scheduled automation runner.  Public schedule tools and the
     dashboard-only approval route only mutate the durable ledger; this loop is
     the production caller that observes due rows and emits at-most-once generic wake signals.  It
     catches per-tick failures so a corrupt schedule row or transient write
     error cannot cancel unrelated keeper/server fibers. It also retires
     finished rows using the configured retention window. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "schedule_runner")
    (fun () ->
      (* Pending startup recovery and the latest successful held set are
         carried by this loop at the existing cadence. *)
      let rec loop runner_state =
        let next_state =
          run_schedule_runner_tick
            ~clock:Time_compat.now
            (Mcp_server.workspace_config state)
            ~state:runner_state
        in
        Eio.Time.sleep clock (Server_schedule_runner_policy.interval_sec_live ());
        loop next_state
      in
      loop initial_schedule_runner_state);
  (* The runner's status also turns, with nothing recorded, when its ticks
     stop finishing; that moment is announced here. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "schedule_runner_staleness")
    (fun () ->
      Server_schedule_runner_staleness.watch ~clock
        ~stale_after_sec:(Server_schedule_runner_policy.stale_after_sec_live ())
        ~finished_at:(fun () ->
          (Schedule_runner_status.snapshot ()).last_tick_finished_at)
        ~on_deadline:(fun () ->
          Server_schedule_invalidation.announce
            ~base_path:(Mcp_server.workspace_config state).base_path));
  (* A schedule created with [until_github_run] becomes due when its GitHub
     run completes, and one created with [until_github_checks] when every
     check run of its commit has completed. This loop reads each watched run or
     commit and moves the due time; the runner above then wakes the Keeper. It
     keeps no state of its own: the schedule row is the record of the watch. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "schedule_run_watch")
    (fun () ->
      Server_schedule_run_watch.run
        ~clock
        ~config:(Mcp_server.workspace_config state));
  (* Non-public registered tool usage log: durable JSONL observability. *)
  Tool_usage_log.init
    ~base_path:(Mcp_server.workspace_config state).base_path
    ();
  (* Inject keeper FD/disk pressure handling at the boundary so the generic
     Tool_usage_log surface does not reference the keeper subsystem directly
     (Tool->Keeper dependency direction; this server module is the right place
     to name keeper, since the server orchestrates keepers). *)
  Tool_usage_log.install ~on_io_failure:(fun ~site exn ->
    Keeper_fd_pressure.note_exception ~site exn;
    Keeper_disk_pressure.note_exception ~site exn);
  (* Keeper tool call I/O log: full input/output for dashboard inspector *)
  Keeper_tool_call_log.init
    ~base_path:(Mcp_server.workspace_config state).base_path
    ();
  Keeper_tool_call_log.start_flush_fiber ~sw ~clock;
  (* Transition-audit forensics writes leave the keeper hot path: recorders
     enqueue and this fiber drains (2026-06-10 fleet-freeze fix — the inline
     append serialized all keepers on one store mutex). *)
  Keeper_transition_audit.start_flush_fiber ~sw ~clock;
  (* Seed recent turn pulses for all configured keepers from their decision logs (RFC-0511 S1b) *)
  Keeper_turn_pulse.seed_all_from_decision_logs
    ~config:(Mcp_server.workspace_config state)
    ();
  Otel_dispatch_hook.install ();
  (* PR-S3: register the OTel/Otel_metric_store dispatch span wrapper. [Tool_dispatch]
     (lib/tool/, masc_tool_dispatch) no longer code-depends on [Tool_telemetry]
     / Otel / Otel_metric_store; the wrapper is injected here at the composition root.
     Without this call [guarded_dispatch] runs with the identity wrapper (no
     span / no [tool_dispatch_total] metric). *)
  Tool_dispatch.set_span_wrapper Tool_telemetry.with_span;
  Otel_metric_store.register_otel_source_once ();
  Otel_runtime_observables.start_store_writer
    ~sw
    ~clock
    ~masc_root:(Workspace.masc_dir (Mcp_server.workspace_config state))
    ();
  start_otel_exporter_background ~sw (fun () -> Otel_spans.setup_exporter ~sw env);
  Shutdown.register ~name:"otel_exporter" ~priority:20 Otel_spans.shutdown;
  (* Wire AGENT_CORE OTLP exporter so AGENT_CORE spans/metrics reach the
     same collector as MASC-native telemetry.  The endpoint is read from
     the same env-var that MASC's own OTLP client uses. *)
  (match Sys.getenv_opt "OTEL_EXPORTER_OTLP_ENDPOINT" with
   | Some endpoint ->
     let config = Agent_core.Otel_export.default_export_config ~endpoint in
     let instance = Agent_core.Otel_tracer.create_instance_eio () in
     let tracer = Agent_core.Otel_tracer.tracer_of_instance instance in
     Runtime_agent_context.set_agent_core_tracer tracer;
     let (_state : Agent_core.Otel_export.t) =
       Agent_core.Otel_export.start_daemon ~sw ~clock:env#clock ~net:env#net ~config instance
     in
     Log.Server.info "AGENT_CORE OTLP exporter daemon started (endpoint=%s)" endpoint
   | None ->
     Log.Server.info "OTEL_EXPORTER_OTLP_ENDPOINT not set; AGENT_CORE telemetry export disabled");
  (* Scheduler-lag probe: 1s sleep, gauge = overshoot. A pure-Eio fiber
     cannot observe a blocked domain from inside while it is blocked, but
     the first tick after the block lands carries the full stall duration,
     which is exactly the post-hoc signal the 2026-06 freeze RCAs lacked. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "eio_loop_lag_probe")
    (fun () ->
      let interval_sec = 1.0 in
      let rec tick () =
        let before = Unix.gettimeofday () in
        Eio.Time.sleep clock interval_sec;
        let lag = Unix.gettimeofday () -. before -. interval_sec in
        Otel_metric_store.set_gauge
          Otel_metric_store.metric_eio_loop_lag_seconds
          (Float.max 0.0 lag);
        tick ()
      in
      tick ());
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "maintenance_cleanup")
    (fun () ->
    let last_prune = ref (Unix.gettimeofday ()) in
    (* Task GC starts due: the first maintenance pass runs it, then every 24h
       of uptime. Servers that restart more often than daily would otherwise
       never run it, since the pass is gated on uninterrupted uptime. *)
    let last_daily_retention = ref 0.0 in
    let last_chat_journal_audit = ref (Unix.gettimeofday ()) in
    let last_checkpoint_object_sweep = ref (Unix.gettimeofday ()) in
    (* Operations the audit has reported: each settled operation is audited
       once per process life. *)
    let chat_journal_audited = ref Keeper_chat_journal_audit.Audited.empty in
    let transition_projection =
      match
        Keeper_event_queue_recovery.owner_budget
          ~max_owners:(Keeper_config.keeper_batch_limit ())
      with
      | Ok budget -> Some (Server_transition_outbox_recovery.create
          ~base_path:config.base_path ~budget ())
      | Error error ->
        Log.Server.error
          "keeper transition outbox maintenance disabled: %s"
          (Keeper_event_queue_recovery.owner_budget_error_to_string error);
        None
    in
    let project_transition_outboxes source =
      Option.iter
        (fun recovery -> Server_transition_outbox_recovery.pulse ~sw recovery source)
        transition_projection
    in
    let delivery_recovery =
      Server_maintenance_delivery_recovery.create
        ~on_settled:(fun ~base_path:_ -> function
          | Server_maintenance_delivery_recovery.Goal_settled _ ->
            Patchbay_goal_producer.wake goal_producer
          | Server_maintenance_delivery_recovery.Broadcast_settled _ -> ())
        ()
    in
    let reconcile_broadcast_mentions () =
      Server_maintenance_delivery_recovery.pulse ~sw
        ~config:(Mcp_server.workspace_config state) delivery_recovery Broadcast_mentions
    in
    let reconcile_goal_events () =
      Server_maintenance_delivery_recovery.pulse ~sw
        ~config:(Mcp_server.workspace_config state) delivery_recovery Goal_effects
    in
    let owned_job_completions = Keeper_owned_job_completion_wake.create ~config () in
    let reconcile_owned_job_completions () =
      Keeper_owned_job_completion_wake.pulse ~sw owned_job_completions
    in
    let settle_check_runs () =
      match Keeper_check_run_service.global () with
      | None -> ()
      | Some service ->
        Eio.Fiber.fork ~sw (fun () ->
          Server_bootstrap_loops_fiber.run_steps
            ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "maintenance")
            [ "check_run_notices", fun () -> Keeper_check_run_service.settle_owed service ])
    in
    let replay_discord_passive () =
      let base_dir = (Mcp_server.workspace_config state).base_path in
      Server_discord_in_process_gateway.replay_pending_passive ~base_dir
    in
    let unread_tool_results =
      Keeper_client_tool_outbox_wake.create ~config
        ~settle_lost_waits:Keeper_receipt_wait_sweep.settle_lost in
    let reconcile_unread_tool_results () =
      Keeper_client_tool_outbox_wake.pulse ~sw unread_tool_results
    in
    (* Every registered Keeper has its Memory writer, and the writer of a
       Keeper that left the registry is retired (RFC
       librarian-call-only-proposes §9.5). *)
    let pulse_memory_writers () =
      if Runtime_account_access.is_multi_account ()
      then ()
      else
        Option.iter
          (fun writers ->
             Librarian_writers.pulse
               writers
               (Keeper_memory_writers.registered ~base_path:config.base_path))
          (Keeper_memory_writers.find ~base_path:config.base_path)
    in
    (* Each step of a pass has its own boundary. The steps do not depend on
       one another, so a step that raises is logged as that step's failure
       and the steps after it, and the next tick, still run. Without the
       boundary one raise ended this fiber: no step ran again until the
       server restarted, the Memory writers' pulse among them. *)
    let run_steps =
      Server_bootstrap_loops_fiber.run_steps
        ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "maintenance")
    in
    run_steps
      [ "goal_events", reconcile_goal_events
      ; "owned_job_completions", reconcile_owned_job_completions
      ; "discord_passive_replay", replay_discord_passive
      ; "unread_tool_results", reconcile_unread_tool_results
      ; ( "transition_outboxes"
        , fun () -> project_transition_outboxes Server_transition_outbox_recovery.Startup )
      ];
    let rec loop () =
      Eio.Time.sleep clock maintenance_tick_sec;
      run_steps
        [ (* A payout that could not be prepared (a Task or the links did not
             read) is tried again on this tick. *)
          "candle_payout", Candle_payout_worker.pulse
        ; "candle_receipts", Candle_shop_receipts.wake
        ; ( "curator_pending_observations"
          , fun () ->
              Server_workspace_memory_curator.retry_pending_observations
                ~base_path:(Mcp_server.workspace_config state).base_path )
        ; ( "transition_outboxes"
          , fun () -> project_transition_outboxes Server_transition_outbox_recovery.Maintenance )
        ; "broadcast_mentions", reconcile_broadcast_mentions
        ; "goal_events", reconcile_goal_events
        ; "owned_job_completions", reconcile_owned_job_completions
        ; "check_runs", settle_check_runs
        ; "keeper_forks", reconcile_forks
        ; "discord_passive_replay", replay_discord_passive
        ; "unread_tool_results", reconcile_unread_tool_results
        ; "memory_writers", pulse_memory_writers
        ; (* A Task move or a webhook delivery whose routing pass did not
             finish is still in its store, and is routed again on this
             tick. With both stores empty this reads each once. The end of
             an add-on act or a deliberation that its host listed and has
             not published is published again here too. *)
          "patchbay_sources", (fun () -> Patchbay_runtime.recover_sources ~config)
        ];
      (try
         Sse.cleanup_stale ();
         let evicted_events = Sse.cleanup_expired_events () in
         if evicted_events > 0
         then
           (* SSE replay-buffer eviction is periodic housekeeping; failed
               sends and stale connection reaping remain visible elsewhere. *)
           Log.Server.routine "Evicted %d expired SSE buffer events" evicted_events;
         let sse_guards_reaped = Server_mcp_transport_http_conn.reap_stale_guards () in
         let http_guards_reaped = Server_mcp_transport_http.reap_stale_guards () in
         let is_active sid =
           Server_mcp_transport_http_conn.is_active_sse_session sid
           || Server_mcp_transport_http.is_active_sse_session sid
         in
         let sessions_reaped =
           Server_mcp_transport_http_session.reap_stale_sessions
             ~base_path:config.base_path
             ~is_active_session:is_active
         in
         if sse_guards_reaped + http_guards_reaped + sessions_reaped > 0
         then
           Log.Server.info
             "reaped %d SSE guards + %d HTTP guards + %d stale sessions"
             sse_guards_reaped
             http_guards_reaped
             sessions_reaped;
         let ext_reaped = Sse.reap_dead_external_subscribers () in
         if ext_reaped > 0
         then Log.Server.info "reaped %d dead external subscribers" ext_reaped;
         (* Periodic JSONL prune: every 24h, clean dated JSONL files *)
         let now = Unix.gettimeofday () in
         if now -. !last_prune >= Masc_time_constants.day
         then (
           last_prune := now;
           try
             let config = Mcp_server.workspace_config state in
             let outcome =
               (* Window and stores are shared with the startup pass in
                  Server_runtime_startup_maintenance. *)
               Server_runtime_startup_maintenance.prune_jsonl_at_resolved_window
                 ~base_path:config.base_path
             in
             if outcome.pruned > 0
             then
               Log.Server.info
                 "periodic JSONL prune: pruned %d day-files (retention=%dd)"
                 outcome.pruned
                 outcome.days
           with
           | Eio.Cancel.Cancelled _ as e -> raise e
           | exn ->
             Log.Server.error "periodic JSONL prune failed: %s" (Printexc.to_string exn));
         (* Task archive on its own 24h cadence (F-06 / D6-11): the backlog
            only shrank when an operator ran the manual masc_gc tool, so
            terminal tasks accumulated unbounded — 95% of backlog.json bytes
            at the 2026-10-07 audit. Archive-first and lock-serialised
            (#40427/#40571), so automating it is safe; the retention window
            is a runtime setting, not a wall-clock kill. Its own block, not
            the JSONL-prune try above: a prune failure must not starve task
            archival for another 24h. *)
         if now -. !last_daily_retention >= Masc_time_constants.day
         then begin
           last_daily_retention := now;
           (try
              run_periodic_task_gc
                (Mcp_server.workspace_config state)
                ~days:(Runtime_params.get Runtime_settings.task_archive_retention_days)
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.error "daily task gc failed: %s" (Printexc.to_string exn));
           (* Its own try: a walk prune failure must not stop the next day's
              task archival, nor the other way round. *)
           (try
              Patchbay_walk_host.prune
                ~config:(Mcp_server.workspace_config state)
                ~retention_days:
                  (Env_config_keeper.KeeperPatchWalks.answer_retention_days ())
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.error "patch walk answer prune failed: %s"
                (Printexc.to_string exn));
           (* Its own try: compaction DB maintenance is best-effort and must
              never stop task archival, walk pruning, or sibling keepers. *)
           (try
              let keepers_dir =
                Config_dir_resolver.keepers_dir_for_base_path
                  ~base_path:(Mcp_server.workspace_config state).base_path
              in
              let entries =
                Domain_pool_ref.submit_io_or_inline
                  ~name:__FUNCTION__
                  (fun () ->
                     match Unix.stat keepers_dir with
                     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> []
                     | { Unix.st_kind = Unix.S_DIR; _ } ->
                       let names = Sys.readdir keepers_dir in
                       Array.sort String.compare names;
                       Array.to_list names
                       |> List.filter_map (fun entry ->
                         if not (Filename.check_suffix entry Keeper_compaction.db_suffix)
                         then None
                         else (
                           let keeper_id =
                             Filename.chop_suffix entry Keeper_compaction.db_suffix
                           in
                           if String.equal keeper_id ""
                           then None
                           else (
                             let path = Filename.concat keepers_dir entry in
                             match Unix.lstat path with
                             | { Unix.st_kind = Unix.S_REG; _ } ->
                               Some (keeper_id, Ok ())
                             | { Unix.st_kind =
                                   ( Unix.S_DIR
                                   | Unix.S_CHR
                                   | Unix.S_BLK
                                   | Unix.S_LNK
                                   | Unix.S_FIFO
                                   | Unix.S_SOCK )
                               ; _
                               } -> None
                             | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
                             | exception Unix.Unix_error (code, fn, arg) ->
                               Some
                                 ( keeper_id
                                 , Error
                                     (Printf.sprintf
                                        "%s(%s): %s"
                                        fn
                                        arg
                                        (Unix.error_message code)) )
                             | exception Sys_error detail ->
                               Some (keeper_id, Error detail))))
                     | { Unix.st_kind =
                           ( Unix.S_REG
                           | Unix.S_CHR
                           | Unix.S_BLK
                           | Unix.S_LNK
                           | Unix.S_FIFO
                           | Unix.S_SOCK )
                       ; _
                       } -> [])
              in
              List.iter
                (fun (keeper_id, entry_result) ->
                   match entry_result with
                   | Error detail ->
                     Log.Keeper.debug
                       ~keeper_name:keeper_id
                       "compaction sqlite maintain skipped: %s"
                       detail
                   | Ok () ->
                     (try
                        match Keeper_compaction.maintain ~keepers_dir ~keeper_id () with
                        | Ok () -> ()
                        | Error err ->
                          Log.Keeper.debug
                            ~keeper_name:keeper_id
                            "compaction sqlite maintain skipped: %s"
                            (Keeper_compaction.store_error_to_string err)
                      with
                      | Eio.Cancel.Cancelled _ as e -> raise e
                      | exn ->
                        Log.Keeper.debug
                          ~keeper_name:keeper_id
                          "compaction sqlite maintain skipped: %s"
                          (Printexc.to_string exn)))
                entries
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.warn
                "compaction sqlite maintain sweep failed: %s"
                (Printexc.to_string exn));
           (try
              let retention_days =
                Env_config_runtime_services.Maintenance.jsonl_retention_days ()
              in
              match
                External_activity.prune
                  ~base_path:(Mcp_server.workspace_config state).base_path
                  ~retention_days
              with
              | Ok 0 -> ()
              | Ok pruned ->
                Log.Server.info
                  "external activity prune: pruned %d row(s) (retention=%dd)"
                  pruned
                  retention_days
              | Error External_activity.Unavailable ->
                Log.Server.error
                  "external activity prune failed: store unavailable"
              | Error External_activity.Invalid_cursor ->
                Log.Server.error
                  "external activity prune failed: invalid cursor"
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.error "external activity prune failed: %s"
                (Printexc.to_string exn));
           (try
              let retention_days =
                Env_config_runtime_services.Maintenance.jsonl_retention_days ()
              in
              match
                Lane_webhook_ingress_store.prune_settled
                  ~config:(Mcp_server.workspace_config state)
                  ~retention_days
              with
              | Ok 0 -> ()
              | Ok pruned ->
                Log.Server.info
                  "webhook inbox prune: pruned %d row(s) (retention=%dd)"
                  pruned
                  retention_days
              | Error err ->
                Log.Server.error
                  "webhook inbox prune failed: %s"
                  (Lane_webhook_ingress_store.error_to_string err)
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.error "webhook inbox prune failed: %s"
                (Printexc.to_string exn))
         end;
         (* Dual-write consistency audit of the chat event
            journal against keeper_chat_store. Runs hourly — far more often
            than the 30d journal retention prune, so the audit window is never
            silently clipped. Mismatches are metrics + logs; nothing here
            raises. *)
         if now -. !last_chat_journal_audit >= Masc_time_constants.hour
         then begin
           last_chat_journal_audit := now;
           (try
              let base_dir = (Mcp_server.workspace_config state).base_path in
              (* Whether a journal may still be appended is the chat operation
                 registry's answer: a queued or running row is a live turn.
                 A terminal row, no row, or a keeper the inventory no longer
                 holds (nothing can run its turns) is settled. Every other
                 registry outcome is transient and leaves the file for the
                 next pass. *)
              let liveness ~keeper_name ~operation_id =
                match Keeper_owner.Chat_operation.Operation_id.of_string operation_id with
                | Error _ ->
                  (* Not an operation id the registry can hold, so no turn
                     of the registry's can be appending to it. *)
                  Keeper_chat_journal_audit.Turn_settled
                | Ok operation_id ->
                  (match
                     Keeper_owner_registry.exact_operation
                       ~base_path:base_dir
                       ~keeper_name
                       operation_id
                   with
                   | Ok
                       (Some
                          { Keeper_owner.Chat_operation.state =
                              ( Keeper_owner.Chat_operation.Queued
                              | Keeper_owner.Chat_operation.Running _ )
                          ; _
                          }) -> Keeper_chat_journal_audit.Turn_running
                   | Ok
                       (Some
                          { Keeper_owner.Chat_operation.state =
                              ( Keeper_owner.Chat_operation.Succeeded _
                              | Keeper_owner.Chat_operation.Failed _
                              | Keeper_owner.Chat_operation.Cancelled _ )
                          ; _
                          })
                   | Ok None
                   | Error
                       (Keeper_owner_registry.Command_lookup_failed
                          (Keeper_owner_registry.Owner_not_found _)) ->
                     Keeper_chat_journal_audit.Turn_settled
                   | Error
                       (( Keeper_owner_registry.Command_lookup_failed
                            ( Keeper_owner_registry.Inventory_not_installed _
                            | Owner_unavailable _
                            | Owner_initialization_failed _
                            | Inventory_stopping )
                        | Command_lifecycle_reserved _
                        | Command_rejected _ ) as error) ->
                     Keeper_chat_journal_audit.Registry_unanswered
                       (Keeper_owner_registry.command_error_to_string error))
              in
              let results, audited =
                Keeper_chat_journal_audit.sweep
                  ~base_dir
                  ~lookback_sec:(2. *. Masc_time_constants.hour)
                  ~liveness
                  ~audited:!chat_journal_audited
                  ()
              in
              chat_journal_audited := audited;
              List.iter
                (fun (keeper, operation_id, verdict) ->
                   match verdict with
                   | Keeper_chat_journal_audit.Match -> ()
                   | (Keeper_chat_journal_audit.Journal_missing | Keeper_chat_journal_audit.Journal_truncated | Keeper_chat_journal_audit.Mismatch _ | Keeper_chat_journal_audit.Journal_unreadable _ | Keeper_chat_journal_audit.Journal_corrupt _ | Keeper_chat_journal_audit.Journal_unsupported_version _ | Keeper_chat_journal_audit.Store_unreadable _ | Keeper_chat_journal_audit.Liveness_unknown _) as verdict -> Otel_metric_store.inc_counter
                       Keeper_metrics.(to_string ChatJournalAuditMismatches)
                       ~labels:
                         [ "keeper", keeper
                         ; "verdict", Keeper_chat_journal_audit.verdict_label verdict
                         ]
                       ();
                     Log.Keeper.error
                       "chat-journal-audit keeper=%s op=%s verdict=%s"
                       keeper
                       operation_id
                       (Keeper_chat_journal_audit.show_verdict verdict))
                results
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.warn
                "chat journal audit sweep failed: %s"
                (Printexc.to_string exn))
         end;
         (* Periodic orphaned checkpoint object GC: runs hourly off-domain,
            skipping sessions with a checkpoint save in flight and objects
            newer than one sweep interval so concurrent saves cannot race
            with object unlinking. *)
         if now -. !last_checkpoint_object_sweep >= Masc_time_constants.hour
         then begin
           last_checkpoint_object_sweep := now;
           (try
              let base_dir = (Mcp_server.workspace_config state).base_path in
              let runtime_root =
                (Workspace.backend_config_for base_dir).Backend_types.base_path
              in
              let memory_dir =
                Config_dir_resolver.keepers_dir_for_base_path ~base_path:base_dir
              in
              match
                Keeper_checkpoint_object_sweep.run_periodic
                  ~min_age_seconds:Masc_time_constants.hour
                  ~runtime_root
                  ~memory_dir
              with
              | Ok { sessions; roots; kept; removed; removed_bytes; failures } ->
                if removed > 0 || failures <> [] then
                  Log.Server.info
                    "periodic checkpoint object sweep: sessions=%d roots=%d kept=%d removed=%d bytes=%d failures=%d"
                    sessions roots kept removed removed_bytes (List.length failures);
                List.iter
                  (fun failure ->
                     Log.Server.warn "periodic checkpoint object sweep: %s" failure)
                  failures
              | Error error ->
                Log.Server.warn
                  "periodic checkpoint object sweep skipped: %s"
                  (Keeper_checkpoint_object_sweep.error_to_string error)
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Server.warn
                "periodic checkpoint object sweep failed: %s"
                (Printexc.to_string exn))
         end
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
         Log.Server.error "cleanup loop iteration failed: %s" (Printexc.to_string exn));
      loop ()
    in
    loop ());
  (* Periodic repository sync: fetch repositories with auto_sync enabled. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "repo_sync")
    (fun () ->
    let sync_once () =
      try
        let now = Int64.of_float (Eio.Time.now clock) in
        match Repo_sync.sync_all ~base_path:(Mcp_server.workspace_config state).base_path ~now with
        | Ok synced ->
          List.iter
            (fun ((repo : Repo_manager_types.repository), outcome) ->
              match outcome with
              | Repo_sync.Already_current -> ()
              | Repo_sync.Advanced { behind } ->
                Log.Server.info
                  "repo_sync: %s advanced %d commit(s) to origin/%s"
                  repo.id behind repo.default_branch
              | Repo_sync.Skipped_dirty { staged; unstaged; conflicted } ->
                Log.Server.warn
                  "repo_sync: %s not advanced (dirty tree: staged=%d unstaged=%d conflicted=%d)"
                  repo.id staged unstaged conflicted
              | Repo_sync.Skipped_not_on_default_branch { current } ->
                Log.Server.warn
                  "repo_sync: %s not advanced (checked out %s, default %s)"
                  repo.id current repo.default_branch
              | Repo_sync.Fast_forward_refused { behind; reason } ->
                Log.Server.warn
                  "repo_sync: %s is %d commit(s) behind but fast-forward was refused: %s"
                  repo.id behind reason
              | Repo_sync.Advance_inspect_failed { reason } ->
                Log.Server.warn
                  "repo_sync: %s advance inspection failed: %s" repo.id reason)
            synced;
          if synced <> []
          then Log.Server.info "repo_sync: synced %d repositories" (List.length synced)
        | Error msg -> Log.Server.warn "repo_sync: sync_all failed: %s" msg
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn -> Log.Server.error "repo_sync: iteration failed: %s" (Printexc.to_string exn)
    in
    let rec sync_loop () =
      (* Read before each wait, outside the [try]: a reader that raised there
         would read as a failed sleep and sync again at once, every time. *)
      let interval = Env_config_runtime_services.Timeouts.repo_sync_interval_sec () in
      (try Eio.Time.sleep clock interval with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn -> Log.Server.error "repo_sync: sleep failed: %s" (Printexc.to_string exn));
      sync_once ();
      sync_loop ()
    in
    sync_once ();
    sync_loop ());
  (* The runtime probe runs on the server's clock from boot, so the first
     dashboard request finds a value rather than a [warming_up] placeholder
     (which reads as "runtime down" to an operator). *)
  Server_dashboard_http_runtime_info.start_dashboard_runtime_probe_loop ~sw ~clock;
  let resolved_base = (Mcp_server.workspace_config state).base_path in
  let masc_dir = Workspace.masc_dir (Mcp_server.workspace_config state) in
  resolved_base, masc_dir
;;
