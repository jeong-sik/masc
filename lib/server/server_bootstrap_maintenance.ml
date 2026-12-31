let fork_logged_fiber = Server_bootstrap_loops_fiber.fork_logged_fiber
let log_server_fiber_crash = Server_bootstrap_loops_fiber.log_server_fiber_crash

let recover_keeper_msg_requests ~base_path =
  let report = Keeper_execute_background.recover ~base_path in
  let still_open = List.length report.record_errors in
  let store_errors = List.length report.store_errors in
  if
    report.answered > 0
    || report.never_started > 0
    || report.cut_off > 0
    || still_open > 0
    || store_errors > 0
    || report.staging_files_deleted > 0
    || report.staging_files_preserved > 0
  then
    Log.Server.info
      "keeper_msg_async: startup recovery answered=%d never_started=%d cut_off=%d still_open=%d store_errors=%d staging_inspected=%d staging_deleted=%d staging_preserved=%d"
      report.answered
      report.never_started
      report.cut_off
      still_open
      store_errors
      report.staging_files_inspected
      report.staging_files_deleted
      report.staging_files_preserved;
  report
;;

(* A restart empties the usage table; the reports are still on disk. A store
   that cannot be read leaves the table empty and does not stop the start. *)
let restore_provider_usage config =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let scopes =
    Runtime_instance.distinct_quota_scopes
      (Option.to_list snapshot.Runtime.rs_default_runtime @ snapshot.Runtime.rs_runtimes)
  in
  match Server_provider_usage_history.restore config ~now:(Time_compat.now ()) ~scopes with
  | Ok () -> ()
  | Error detail ->
    Log.Server.warn "provider usage reports were not read back at start: %s" detail
;;

let register_lane_addon_runners ~net ~(config : Workspace.config) =
  Lane_addon_exports.register_skill_export_handler
    Server_skill_snapshot_runtime.publish_lane_skills;
  Lane_addon_instance.install_mac_apps_switch Keeper_lane_addon_runtime.may_use_mac_apps;
  Server_lane_addon_sampling.register ~config ~net;
  Lane_addon_host_cycle.register_exact_runner
    (Server_lane_addon_exact.runner ~base_path:config.base_path);
  Lane_addon_host_cycle.register_web_search_runner Tool_misc_web_search.addon_search_runner;
  Lane_addon_host_cycle.register_github_reader
    (Server_repository_pulls.lane_addon_github ~now:Time_compat.now
       ~http_post:Server_repository_pulls.default_http_post ~config);
  Lane_addon_instance.register_owed_scheduled_acts Server_schedule_consumers.owed_lane_acts
;;

(* A group's runs are part of Query.patchbay, so a change to them is announced as
   a patchbay change. *)
let start_check_runs ~(config : Workspace.config) () =
  match
    Keeper_check_run_service.boot ~base_path:config.base_path
      ~on_change:(fun () -> Workspace_dataset_event.announce Workspace_dataset_event.Patchbay)
      ~publish_end:(Patchbay_kept_sources.publish_check_end ~config)
  with
  | Ok (_ : Keeper_check_run_service.t) -> ()
  | Error `Already_installed -> Log.Server.warn "check run service was already installed"
;;

(* A patch walk's base outlives its run only when the server stopped in the
   middle of it; no walk of this server has started yet. *)
let sweep_patch_walks ~(config : Workspace.config) () =
  match Keeper_patch_walk_run.sweep ~base_path:config.base_path with
  | Ok () -> ()
  | Error why -> Log.Server.warn "patch walk bases left from a previous server: %s" why
;;

(* What the previous server committed and did not finish. *)
let recover_patchbay ~sw ~config =
  (* A receipt left open names a request no worker of this server holds, so it is
     settled once here and never sent again. *)
  Eio.Fiber.fork ~sw (fun () -> Patchbay_runtime.recover_addon_acts ~config);
  (* A deliberation that was running is not run again: its cable's out.degraded
     is published here. *)
  Eio.Fiber.fork ~sw (fun () -> Patchbay_runtime.recover_panel_runs ~config);
  (* A group check that ended before it could wake its Keeper or route its event
     is told and routed here. One that was running is read back as interrupted,
     and its folder on the checker box is removed in the background, since a box
     may be slow or gone. *)
  Option.iter
    (fun service ->
       Eio.Fiber.fork ~sw (fun () ->
         Server_bootstrap_loops_fiber.run_steps
           ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "startup")
           [ "check_run_notices", (fun () -> Keeper_check_run_service.settle_owed service)
           ; "check_run_sweep", (fun () -> Keeper_check_run_service.sweep service)
           ]))
    (Keeper_check_run_service.global ());
  (* A patch walk that was running runs again, unless its answer was stored; a
     result that was not sent is sent. The run bases it left are gone by now
     ([sweep_patch_walks]). *)
  Eio.Fiber.fork ~sw (fun () -> Patchbay_runtime.recover_walks ~config);
  Patchbay_kept_sources.recover_sources ~config
;;

let detach_lanes_at_shutdown ~config =
  Shutdown_hooks.register_lane_addon_shutdown (fun () ->
    match Lane_addon_configuration_pass.detach_native_for_shutdown ~config with
    | Error message ->
      Log.Server.warn "[Shutdown] LANE: native instances were not detached: %s" message
    | Ok [] -> Log.Server.info "[Shutdown] LANE: no native instance to detach"
    | Ok detached ->
      List.iter
        (fun (d : Lane_addon_configuration_pass.Shutdown_detach.t) ->
          match d.settlement with
          | Ok () ->
            Log.Server.info "[Shutdown] LANE: %s (%s) detached (%.2fs)"
              d.instance_id d.package_id d.elapsed_s
          | Error reason ->
            Log.Server.warn "[Shutdown] LANE: %s (%s) did not detach (%.2fs): %s"
              d.instance_id d.package_id d.elapsed_s reason)
        detached)
;;

let start_telemetry ~sw ~clock ~env ~config =
  Otel_dispatch_hook.install ();
  Tool_dispatch.set_span_wrapper Tool_telemetry.with_span;
  Otel_metric_store.register_otel_source_once ();
  Otel_runtime_observables.start_store_writer
    ~sw
    ~clock
    ~masc_root:(Workspace.masc_dir config)
    ();
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "otel_exporter_setup")
    (fun () -> Otel_spans.setup_exporter ~sw env);
  Shutdown.register ~name:"otel_exporter" ~priority:20 Otel_spans.shutdown;
  Server_loop_lag_probe.start ~sw ~clock
;;

let maintenance_pass_sec = 60.0

let start_maintenance_jobs ~sw ~clock ~(config : Workspace.config) ~goal_producer ~reconcile_forks =
  let base_path = config.base_path in
  let project_transition_outboxes =
    match
      Keeper_event_queue_recovery.owner_budget
        ~max_owners:(Keeper_config.keeper_batch_limit ())
    with
    | Ok budget ->
      Server_transition_outbox_recovery.pulse ~sw
        (Server_transition_outbox_recovery.create ~base_path ~budget ())
    | Error error ->
      Log.Server.error
        "keeper transition outbox maintenance disabled: %s"
        (Keeper_event_queue_recovery.owner_budget_error_to_string error);
      ignore
  in
  let deliveries =
    Server_maintenance_delivery_recovery.create
      ~on_settled:(fun ~base_path:_ -> function
        | Server_maintenance_delivery_recovery.Goal_settled _ ->
          Patchbay_goal_producer.wake goal_producer
        | Server_maintenance_delivery_recovery.Broadcast_settled _ -> ())
      ()
  in
  let deliver kind () =
    Server_maintenance_delivery_recovery.pulse ~sw ~config deliveries kind
  in
  let settle_check_runs () =
    Option.iter
      (fun service ->
         fork_logged_fiber
           ~sw
           ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "maintenance" "check_runs")
           (fun () -> Keeper_check_run_service.settle_owed service))
      (Keeper_check_run_service.global ())
  in
  let replay_discord_passive () =
    Server_discord_in_process_gateway.replay_pending_passive ~base_dir:base_path
  in
  let unread_tool_results =
    Keeper_client_tool_outbox_wake.create ~config
      ~settle_open_runs:Keeper_execute_background.settle_open_runs
      ~settle_lost_waits:Keeper_receipt_wait_sweep.settle_lost
  in
  let wake_for_unread_tool_results () =
    Keeper_client_tool_outbox_wake.pulse ~sw unread_tool_results
  in
  let superseded_docker_containers = Server_superseded_docker_containers.create ~config in
  Server_bootstrap_loops_fiber.run_steps
    ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "startup")
    [ "goal_events", deliver Goal_effects
    ; "discord_passive_replay", replay_discord_passive
    ; "unread_tool_results", wake_for_unread_tool_results
    ; "transition_outboxes", (fun () -> project_transition_outboxes Startup)
    ];
  let open Server_periodic_jobs in
  let daily = every Masc_time_constants.day in
  let hourly = every Masc_time_constants.hour in
  start ~sw ~clock ~label:"maintenance" ~pass_every_s:maintenance_pass_sec
    [ (* A payout that could not be prepared, because a Task or the links did not
         read, is tried again here. *)
      each_pass "candle_payout" Candle_payout_worker.pulse
    ; each_pass "candle_receipts" Candle_shop_receipts.wake
    ; each_pass "curator_pending_observations" (fun () ->
        Server_workspace_memory_curator.retry_pending_observations ~base_path)
    ; each_pass "transition_outboxes" (fun () -> project_transition_outboxes Maintenance)
    ; each_pass "broadcast_mentions" (deliver Broadcast_mentions)
    ; each_pass "goal_events" (deliver Goal_effects)
    ; each_pass "check_runs" settle_check_runs
    ; each_pass "keeper_forks" reconcile_forks
    ; each_pass "discord_passive_replay" replay_discord_passive
    ; each_pass "unread_tool_results" wake_for_unread_tool_results
    ; (* Every server sends it: the server of several people runs the operator's
         Keepers too, and a reader that rests waits for it
         (RFC librarian-call-only-proposes §9.5). *)
      each_pass "memory_writers" (fun () -> Keeper_memory_writers.pulse ~base_path)
    ; (* A Task move or a webhook delivery whose routing pass did not finish is
         still in its store and is routed again here. The end of an add-on act or
         a deliberation that its host listed and has not published is published
         again here too. *)
      each_pass "patchbay_sources" (fun () -> Patchbay_kept_sources.recover_sources ~config)
    ; (* A turn's end removes nothing itself. The pass finds what it left, also
         when the server restarted in between or a removal failed. *)
      each_pass "superseded_docker_containers" (fun () ->
        Server_superseded_docker_containers.pulse ~sw superseded_docker_containers)
    ; each_pass "idle_connections" (fun () -> Server_idle_connections.reap ~base_path)
    ; (* The start of the server prunes them too. *)
      daily After_one_period "day_files" (fun () -> Server_retention.prune_day_files ~base_path)
    ; daily At_the_first_pass "finished_tasks" (fun () ->
        Server_retention.archive_finished_tasks config
          ~days:File_setting.(read task_archive_retention_days))
    ; daily At_the_first_pass "patch_walk_answers" (fun () ->
        Patchbay_walk_host.prune ~config
          ~retention_days:(Env_config_keeper.KeeperPatchWalks.answer_retention_days ()))
    ; daily At_the_first_pass "compaction_stores" (fun () ->
        Server_retention.maintain_compaction_stores ~base_path)
    ; daily At_the_first_pass "external_activity" (fun () ->
        Server_retention.prune_external_activity ~base_path)
    ; daily At_the_first_pass "webhook_inbox" (fun () ->
        Server_retention.prune_webhook_inbox config)
    ; hourly After_one_period "chat_journal_audit" (Server_chat_journal_audit.auditor ~base_path)
    ; hourly At_the_first_pass "checkpoint_objects" (fun () ->
        Server_retention.sweep_checkpoint_objects ~base_path)
    ]
;;

let start ~sw ~clock ~net ~env ~(config : Workspace.config) =
  let base_path = config.base_path in
  Server_cost_24h_refresh.install ~config ~sw ~clock;
  Server_keeper_build_maintenance.start ~sw ~clock ~config;
  Server_keeper_volume_maintenance.start ~sw ~clock ~config;
  Server_sandbox_volume_gc_report.start ~sw ~clock ~config;
  Server_tool_blob_sweep.start ~sw ~clock ~config;
  restore_provider_usage config;
  Server_provider_usage_history.install config;
  register_lane_addon_runners ~net ~config;
  (* The fork engine owns the BasePath lease and switch, so it registers before
     webhook deliveries are recovered. *)
  let reconcile_forks = Server_keeper_fork_supervision.reconciler ~sw ~clock ~config in
  Server_bootstrap_loops_fiber.run_steps
    ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "startup")
    [ "keeper_forks", reconcile_forks
    ; "check_runs", start_check_runs ~config
    ; "patch_walk_runs", sweep_patch_walks ~config
    ];
  Lane_addon_configuration_pass.start_configuration_service ~config ~sw ~clock;
  Lane_addon_fleet_broadcast.start_fleet_service ~config ~sw ~clock;
  recover_patchbay ~sw ~config;
  (* Goal ledger rows ring goal:<id> jacks. The producer reads now, after every
     ledger write, and after each maintenance pass over the Goal outbox (stages
     RFC section 7.3). *)
  let goal_producer = Patchbay_goal_producer.start ~sw ~config in
  detach_lanes_at_shutdown ~config;
  (* Before a request of this server can submit a worker. The staging files are
     cleaned up here alone, while nothing of this process writes one. *)
  ignore (recover_keeper_msg_requests ~base_path : Keeper_msg_async.recovery_report);
  (* Provider usage windows are otherwise heard only during a turn, so an account
     that is spent, and therefore not picked, would never say when it resets. *)
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "provider_usage_read")
    (fun () ->
      Runtime_provider_usage_read.watch_declared
        ~mgr:(Posix_spawn_process_mgr.foreground_mgr ~clock
          ~grace_seconds:Process_eio.child_exit_grace_seconds)
        ~net
        ~clock
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / base_path));
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "metrics_flush")
    (fun () -> Metrics_store_eio.start_flush_fiber ~clock);
  Shutdown.register ~name:"metrics_flush" ~priority:30 Metrics_store_eio.flush_pending;
  Host_fd_pressure_poller.start ~sw ~clock ~base_path;
  Host_disk_observer.install ~config ~sw ~clock;
  Patchbay_lamp_watch.install ~config ~sw ~clock;
  Patchbay_cable_line_watch.install ~config ~sw ~clock;
  Server_repository_pulls.start ~sw ~clock ~config;
  Server_tool_metrics_recording.start ~base_path;
  Server_schedule_runner_loop.start ~sw ~clock ~config;
  fork_logged_fiber
    ~sw
    ~on_error:(log_server_fiber_crash "schedule_run_watch")
    (fun () -> Server_schedule_run_watch.run ~clock ~config);
  Keeper_tool_call_log.init ~base_path ();
  Keeper_tool_call_log.start_flush_fiber ~sw ~clock;
  Keeper_turn_pulse.seed_all_from_decision_logs ~config ();
  start_telemetry ~sw ~clock ~env ~config;
  start_maintenance_jobs ~sw ~clock ~config ~goal_producer ~reconcile_forks;
  Server_repo_sync_loop.start ~sw ~clock ~base_path
;;
