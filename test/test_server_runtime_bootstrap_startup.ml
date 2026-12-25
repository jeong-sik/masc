open Masc
open Test_server_runtime_bootstrap_fixture

let with_config_input name value f =
  let saved_env = Sys.getenv_opt name in
  let saved_override = Config_boot_overrides.get_opt name in
  (match value with
   | Some v ->
       Unix.putenv name v;
       Config_boot_overrides.set name v
   | None ->
       Unix.putenv name "";
       Config_boot_overrides.clear name);
  Fun.protect
    ~finally:(fun () ->
      (match saved_env with
       | Some prior -> Unix.putenv name prior
       | None -> Unix.putenv name "");
      match saved_override with
      | Some prior -> Config_boot_overrides.set name prior
      | None -> Config_boot_overrides.clear name)
    f

let test_keeper_msg_startup_recovery_settles_disk_only_running_request () =
  with_temp_dir "keeper-msg-startup-recovery" (fun base_path ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let request_id = "startup_recovery_running_0" in
    let active_path =
      match
        Keeper_msg_async.For_testing.active_record_path ~base_path ~request_id
      with
      | Some path -> path
      | None -> Alcotest.fail "startup recovery request id was rejected"
    in
    mkdir_p (Filename.dirname active_path);
    `Assoc
      [ "schema_version", `Int Keeper_msg_async.For_testing.record_schema_version
      ; "request_id", `String request_id
      ; "keeper_name", `String "startup-recovery-keeper"
      ; "base_path", `String (Fs_compat.realpath base_path)
      ; "submitted_by", `String "startup-recovery-caller"
      ; "status", `String "running"
      ; "submitted_at", `Float 1.0
      ; "request_context", `Null
      ]
    |> Yojson.Safe.to_string
    |> Fs_compat.save_file active_path;
    let report =
      Server_bootstrap_maintenance.recover_keeper_msg_requests_on_startup
        ~base_path
    in
    Alcotest.(check int) "startup closed one run" 1 report.cut_off;
    match
      Keeper_msg_async.load_canonical_request
        ~base_path
        ~caller:"startup-recovery-caller"
        request_id
    with
    | Keeper_msg_async.Found (Closed { state = { ending = Cut_off _; _ }; _ }) -> ()
    | Keeper_msg_async.Found (Closed _) ->
      Alcotest.fail "startup recovery recorded another end"
    | Keeper_msg_async.Found (Open _) ->
      Alcotest.fail "startup recovery left the run open"
    | Keeper_msg_async.Absent
    | Keeper_msg_async.Unreadable _
    | Keeper_msg_async.Rejected _ ->
      Alcotest.fail "startup recovery lost the durable request row")
;;

let json_assoc = function
  | `Assoc fields -> fields
  | _ -> Alcotest.fail "expected JSON object"

let json_string_field name json =
  match List.assoc_opt name (json_assoc json) with
  | Some (`String value) -> value
  | Some _ -> Alcotest.failf "field %s is not a string" name
  | None -> Alcotest.failf "missing field %s" name

let json_bool_field name json =
  match List.assoc_opt name (json_assoc json) with
  | Some (`Bool value) -> value
  | Some _ -> Alcotest.failf "field %s is not a bool" name
  | None -> Alcotest.failf "missing field %s" name

let test_otel_exporter_setup_failure_is_soft () =
  Otel_spans.shutdown ~enabled:true ();
  let setup_called = ref false in
  let raised =
    try
      Otel_spans.setup_exporter_with ~enabled:true
        ~endpoint:"http://127.0.0.1:4318"
        ~setup:(fun () ->
          setup_called := true;
          failwith "synthetic otel exporter failure")
        ();
      false
    with _ -> true
  in
  Alcotest.(check bool) "setup invoked" true !setup_called;
  Alcotest.(check bool) "failure does not escape" false raised;
  Alcotest.(check bool) "exporter inactive after failure" false
    (Otel_spans.is_exporter_active ());
  Otel_spans.shutdown ~enabled:true ()

let test_otel_exporter_setup_does_not_block_maintenance_wiring () =
  Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let returned = ref false in
  Server_bootstrap_maintenance.Otel_for_testing.start_exporter_background
    ~sw
    (fun () ->
      Eio.Promise.resolve resolve_started ();
      Eio.Promise.await release);
  returned := true;
  Eio.Promise.await started;
  Alcotest.(check bool)
    "maintenance wiring returns while exporter setup is blocked"
    true
    !returned;
  Eio.Promise.resolve resolve_release ()

let test_retention_does_not_hold_restoration () =
  let previous = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Server_startup_state.For_testing.restore previous)
    (fun () ->
      Server_startup_state.reset ();
      Server_startup_state.mark_state_ready () |> Result.get_ok;
      let batch = Server_startup_state.prepare_lazy_tasks
        ~tasks:(Server_runtime_bootstrap.lazy_startup_task_names ())
      |> Result.get_ok in
      Eio_main.run (fun _ ->
        Eio.Switch.run (fun sw ->
          let entered, entered_r = Eio.Promise.create () in
          let release, release_r = Eio.Promise.create () in
          let finished, finished_r = Eio.Promise.create () in
          Server_runtime_startup_maintenance.start_maintenance ~sw
            ~task:Server_runtime_startup_maintenance.Jsonl_retention
            ~run:(fun () ->
              Eio.Promise.resolve entered_r ();
              Eio.Promise.await release;
              Eio.Promise.resolve finished_r ());
          Eio.Promise.await entered;
          Alcotest.(check bool) "pending restoration remains observable"
            false (Server_startup_state.pending_lazy_tasks () = []);
          Server_startup_state.finish_lazy_task ~batch ~task:"restore_sessions";
          Alcotest.(check (list string)) "held retention does not hold the barrier"
            [] (Server_startup_state.pending_lazy_tasks ());
          let state = Server_startup_state.snapshot () in
          Alcotest.(check bool) "restoration completion publishes ready"
            true (state.phase = Server_startup_state.Ready);
          Alcotest.(check (option string)) "maintenance needs no boot-guard failure"
            None state.last_error;
          Eio.Promise.resolve release_r ();
          Eio.Promise.await finished)))

let test_retention_failure_does_not_fail_owner () =
  let previous = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Server_startup_state.For_testing.restore previous)
    (fun () ->
      Server_startup_state.reset ();
      Server_startup_state.mark_state_ready () |> Result.get_ok;
      let entered = ref false in
      Eio_main.run (fun _ ->
        Eio.Switch.run (fun sw ->
          Server_runtime_startup_maintenance.start_maintenance ~sw
            ~task:Server_runtime_startup_maintenance.Jsonl_retention
            ~run:(fun () -> entered := true; raise Exit)));
      Alcotest.(check bool) "failing maintenance actually ran" true !entered;
      let state = Server_startup_state.snapshot () in
      Alcotest.(check bool) "ordinary maintenance failure leaves owner ready"
        true (state.phase = Server_startup_state.Ready);
      Alcotest.(check (option string)) "maintenance does not fail the startup barrier"
        None state.last_error)

let test_autoboot_failure_classification_is_typed_and_exhaustive () =
  let check_permanent label = function
    | Server_bootstrap_loops.Boot_permanent_stop _ -> ()
    | Server_bootstrap_loops.Boot_started ->
      Alcotest.failf "%s: expected permanent stop, got Boot_started" label
    | Server_bootstrap_loops.Boot_retryable_failure ->
      Alcotest.failf "%s: expected permanent stop, got Boot_retryable_failure" label
  in
  let check_retryable label = function
    | Server_bootstrap_loops.Boot_retryable_failure -> ()
    | Server_bootstrap_loops.Boot_started ->
      Alcotest.failf "%s: expected retryable failure, got Boot_started" label
    | Server_bootstrap_loops.Boot_permanent_stop _ ->
      Alcotest.failf "%s: expected retryable failure, got Boot_permanent_stop" label
  in
  List.iter
    (fun (label, cause) ->
       check_permanent label
         (Server_bootstrap_loops.For_testing.classify_boot_meta_failure_cause cause))
    [ "missing meta", Keeper_runtime.Missing_meta
    ; "config invalid", Keeper_runtime.Config_invalid
    ; "sandbox profile required", Keeper_runtime.Sandbox_profile_required
    ; "sandbox image required", Keeper_runtime.Sandbox_image_required
    ; "sandbox image unresolved", Keeper_runtime.Sandbox_image_unresolved
    ];
  List.iter
    (fun (label, cause) ->
       check_retryable label
         (Server_bootstrap_loops.For_testing.classify_boot_meta_failure_cause cause))
    [ "meta read error", Keeper_runtime.Meta_read_error
    ; "materialization failed", Keeper_runtime.Materialization_failed
    ];
  let paused_denial =
    match
      Keeper_lifecycle_admission.admit_autonomous
        (Keeper_lifecycle_admission.state ~paused:true ~latched_reason:None)
    with
    | Keeper_lifecycle_admission.Autonomous_denied denial -> denial
    | Keeper_lifecycle_admission.Autonomous_admitted ->
      Alcotest.fail "paused state must deny autonomous launch"
  in
  let reservation_snapshot : Keeper_lifecycle_reservation.snapshot =
    { owner_id = "test-owner"
    ; purpose = Keeper_lifecycle_reservation.Keepalive_launch
    }
  in
  List.iter
    (fun (label, outcome) ->
       check_permanent label
         (Server_bootstrap_loops.For_testing.classify_start_keepalive_outcome outcome))
    [ "lifecycle denied (paused)", Keeper_keepalive.Keepalive_lifecycle_denied paused_denial
    ; "account refused", Keeper_keepalive.Keepalive_account_refused "owner disabled"
    ; ( "shutdown reserved"
      , Keeper_keepalive.Keepalive_registration_rejected
          (Keeper_registry.Registration_shutdown_reserved
             (Keeper_shutdown_types.Operation_id.generate ())) )
    ; ( "inactive intake token"
      , Keeper_keepalive.Keepalive_registration_rejected
          Keeper_registry.Registration_intake_token_not_live )
    ; ( "invalid meta entry"
      , Keeper_keepalive.Keepalive_registration_rejected
          (Keeper_registry.Registration_invalid
             (Keeper_registry.Meta_validation_failed { reason = "invalid" })) )
    ; ( "event queue unavailable"
      , Keeper_keepalive.Keepalive_registration_rejected
          (Keeper_registry.Registration_event_queue_unavailable
             { keeper_name = "k"; detail = "corrupt" }) )
    ; ( "turn failure streak unavailable"
      , Keeper_keepalive.Keepalive_registration_rejected
          (Keeper_registry.Registration_turn_failure_streak_unavailable
             { keeper_name = "k"; detail = "corrupt" }) )
    ; ( "terminal FSM state"
      , Keeper_keepalive.Keepalive_fiber_start_rejected
          (Keeper_state_machine.Terminal_state
             { current = Keeper_state_machine.Stopped; attempted_event = "Fiber_started" }) )
    ; ( "server root switch unavailable"
      , Keeper_keepalive.Keepalive_fork_rejected
          Keeper_lane.Server_root_switch_unavailable )
    ];
  List.iter
    (fun (label, outcome) ->
       check_retryable label
         (Server_bootstrap_loops.For_testing.classify_start_keepalive_outcome outcome))
    [ ( "lifecycle reservation contention"
      , Keeper_keepalive.Keepalive_registration_rejected
          (Keeper_registry.Registration_lifecycle_reserved reservation_snapshot) )
    ; ( "validation lifecycle reservation"
      , Keeper_keepalive.Keepalive_registration_rejected
          (Keeper_registry.Registration_invalid
             (Keeper_registry.Lifecycle_transaction_reserved reservation_snapshot)) )
    ; ( "transient FSM transition race"
      , Keeper_keepalive.Keepalive_fiber_start_rejected
          (Keeper_state_machine.Invalid_transition
             { from_phase = Keeper_state_machine.Draining
             ; to_phase = Keeper_state_machine.Running
             ; reason = "draining"
             }) )
    ; "launch callback failed", Keeper_keepalive.Keepalive_launch_callback_failed "transient"
    ; "lane ownership lost", Keeper_keepalive.Keepalive_lane_ownership_lost
    ; ( "transient fork failure"
      , Keeper_keepalive.Keepalive_fork_rejected
          (Keeper_lane.Fork_failed (Failure "transient")) )
    ]

let test_autoboot_retry_loop_stops_on_permanent_failure_and_scope_change () =
  Eio_main.run (fun env ->
    let clock = Eio.Stdenv.clock env in
    (* 1. Transient round 1 followed by permanent refusal on round 2 exits at round 2. *)
    let attempts = ref 0 in
    let stopped = ref None in
    let registered = ref None in
    Eio.Time.with_timeout_exn clock 5.0 (fun () ->
      Server_bootstrap_loops.For_testing.run_autoboot_retry_loop
        ~clock
        ~retry_interval_s:0.001
        ~is_registered:(fun () -> false)
        ~is_scope_current:(fun () -> true)
        ~attempt:(fun round ->
          incr attempts;
          if round = 1
          then Server_bootstrap_loops.Boot_retryable_failure
          else
            Server_bootstrap_loops.Boot_permanent_stop
              (Server_bootstrap_loops.Boot_excluded Keeper_runtime.Paused))
        ~on_stop:(fun round reason -> stopped := Some (round, reason))
        ~on_registered:(fun round -> registered := Some round)
        ());
    Alcotest.(check int) "permanent refusal stops retries immediately" 2 !attempts;
    Alcotest.(check bool) "permanent stop does not report registration" true
      (Option.is_none !registered);
    (match !stopped with
     | Some (2, Server_bootstrap_loops.Boot_excluded Keeper_runtime.Paused) -> ()
     | _ -> Alcotest.fail "expected permanent stop on round 2 with Boot_excluded Paused");
    (* 2. Superseded workspace scope stops retries without another boot attempt. *)
    let scope_current = ref true in
    let scope_attempts = ref 0 in
    let scope_stopped = ref None in
    Eio.Time.with_timeout_exn clock 5.0 (fun () ->
      Server_bootstrap_loops.For_testing.run_autoboot_retry_loop
        ~clock
        ~retry_interval_s:0.001
        ~is_registered:(fun () -> false)
        ~is_scope_current:(fun () -> !scope_current)
        ~attempt:(fun _round ->
          incr scope_attempts;
          scope_current := false;
          Server_bootstrap_loops.Boot_retryable_failure)
        ~on_stop:(fun round reason -> scope_stopped := Some (round, reason))
        ~on_registered:(fun _ -> Alcotest.fail "superseded scope must not register")
        ());
    Alcotest.(check int) "superseded scope halts after first round" 1 !scope_attempts;
    (match !scope_stopped with
     | Some (2, Server_bootstrap_loops.Boot_workspace_superseded) -> ()
     | _ -> Alcotest.fail "expected Boot_workspace_superseded on round 2");
    (* 3. Transient failure that recovers on round 2 reports registration and exits. *)
    let recover_attempts = ref 0 in
    let recovered = ref None in
    Eio.Time.with_timeout_exn clock 5.0 (fun () ->
      Server_bootstrap_loops.For_testing.run_autoboot_retry_loop
        ~clock
        ~retry_interval_s:0.001
        ~is_registered:(fun () -> false)
        ~is_scope_current:(fun () -> true)
        ~attempt:(fun round ->
          incr recover_attempts;
          if round = 1
          then Server_bootstrap_loops.Boot_retryable_failure
          else Server_bootstrap_loops.Boot_started)
        ~on_stop:(fun _ _ -> Alcotest.fail "recovered keeper must not report permanent stop")
        ~on_registered:(fun round -> recovered := Some round)
        ());
    Alcotest.(check int) "transient failure retried until started" 2 !recover_attempts;
    Alcotest.(check (option int)) "registered on round 2" (Some 2) !recovered)

let test_startup_state_json () =
  Server_startup_state.reset ();
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  let batch = Server_startup_state.prepare_lazy_tasks
    ~tasks:[ "restore_sessions"; "keeper_bootstrap" ]
  |> Result.get_ok in
  Server_startup_state.finish_lazy_task ~batch ~task:"restore_sessions";
  Server_startup_state.fail_lazy_task ~batch ~task:"keeper_bootstrap"
    ~error:"keeper failed";
  let json = Server_startup_state.to_yojson () in
  Alcotest.(check string) "phase becomes degraded" "degraded"
    (json_string_field "phase" json);
  Alcotest.(check bool) "state remains ready" true
    (json_bool_field "state_ready" json);
  Alcotest.(check string) "last error recorded" "keeper failed"
    (json_string_field "last_error" json);
  Alcotest.(check (list string))
    "startup snapshot exposes only lifecycle and diagnostics"
    (List.sort String.compare
       [ "phase"; "state_ready"; "pending_lazy_tasks"; "last_error";
         "path_diagnostics"; "config_resolution"; "elapsed_sec";
         "step"; "idle_sec"; "stall_timeout_sec"; "product";
         "model_runtime" ])
    (json |> json_assoc |> List.map fst |> List.sort String.compare);
  let product = List.assoc "product" (json_assoc json) in
  Alcotest.(check (list string))
    "product snapshot exposes only owned state dimensions"
    (List.sort String.compare
       [ "lifecycle"; "lazy_tasks"; "readiness"; "last_error";
         "flat_phase" ])
    (product |> json_assoc |> List.map fst |> List.sort String.compare)

let test_startup_state_catalog_degraded_survives_lazy_activation () =
  Server_startup_state.reset ();
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  let batch = Server_startup_state.prepare_lazy_tasks ~tasks:[ "restore_sessions" ]
  |> Result.get_ok in
  Server_startup_state.mark_degraded
    ~error:"startup catalog validation failed: synthetic";
  Server_startup_state.finish_lazy_task ~batch ~task:"restore_sessions";
  let current = Server_startup_state.snapshot () in
  Alcotest.(check string) "phase stays degraded after lazy task completes"
    "degraded"
    (Server_startup_state.phase_to_string current.phase);
  Alcotest.(check bool) "ready flag stays true after degradation" true
    current.state_ready;
  Alcotest.(check (option string))
    "catalog validation error is preserved"
    (Some "startup catalog validation failed: synthetic")
    current.last_error

let test_startup_state_concurrent_lazy_completions_preserve_all_updates () =
  let previous = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Server_startup_state.For_testing.restore previous)
    (fun () ->
      let tasks = List.init 4 (Printf.sprintf "lazy-%d") in
      for _iteration = 1 to 32 do
        Server_startup_state.reset ();
        Server_startup_state.mark_state_ready () |> Result.get_ok;
        let batch = Server_startup_state.prepare_lazy_tasks ~tasks |> Result.get_ok in
        let ready = Atomic.make 0 in
        let workers =
          List.map
            (fun task ->
              Domain.spawn (fun () ->
                ignore (Atomic.fetch_and_add ready 1 : int);
                while Atomic.get ready < List.length tasks do
                  Domain.cpu_relax ()
                done;
                Server_startup_state.finish_lazy_task ~batch ~task))
            tasks
        in
        List.iter Domain.join workers;
        Alcotest.(check (list string))
          "all concurrent completions are retained"
          []
          (Server_startup_state.pending_lazy_tasks ())
      done)

let test_startup_state_liveness () =
  Server_startup_state.reset ();
  Alcotest.(check bool) "is_live returns true even during init" true
    (Server_startup_state.is_live ());
  Alcotest.(check bool) "elapsed_since_start is non-negative" true
    (Server_startup_state.elapsed_since_start () >= 0.0)

let test_startup_state_lazy_inventory_does_not_publish_readiness () =
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  (match
     Server_startup_state.prepare_lazy_tasks
       ~tasks:[ "restore_sessions" ]
   with
   | Ok _ -> ()
   | Error error ->
     Alcotest.fail
       (Server_startup_state.lazy_prepare_error_to_string error));
  let current = Server_startup_state.snapshot () in
  Alcotest.(check bool) "lazy inventory remains not ready" false current.state_ready;
  Alcotest.(check string) "startup remains blocking" "blocking"
    (Server_startup_state.phase_to_string current.phase);
  Alcotest.(check (list string))
    "autoboot observes the complete lazy barrier"
    [ "restore_sessions" ]
    current.pending_lazy_tasks;
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  let ready = Server_startup_state.snapshot () in
  Alcotest.(check bool) "consumer ACK may publish readiness" true ready.state_ready;
  Alcotest.(check string) "pending lazy work projects lazy phase" "lazy"
    (Server_startup_state.phase_to_string ready.phase)

let test_startup_failure_disposition_requires_readiness_for_degraded_serving () =
  Alcotest.(check bool)
    "pre-ready failure is fatal"
    true
    (match
       Server_runtime_bootstrap.startup_failure_disposition ~state_ready:false
     with
     | Server_runtime_bootstrap.Fatal_pre_ready -> true
     | Server_runtime_bootstrap.Degraded_after_ready -> false);
  Alcotest.(check bool)
    "post-ready failure may degrade"
    true
    (match
       Server_runtime_bootstrap.startup_failure_disposition ~state_ready:true
     with
     | Server_runtime_bootstrap.Degraded_after_ready -> true
     | Server_runtime_bootstrap.Fatal_pre_ready -> false)

(* [bootstrap.startup_stall_sec] reaches the watchdog through the boot store,
   where the loader leaves it. Once a case in this binary has loaded a
   runtime.toml the name is file-owned, so the environment alone would not
   move the reader; [with_config_input] sets the store too. *)
let test_stall_timeout_setting () =
  let name = Env_config_runtime.Transport.startup_stall_env in
  with_config_input name (Some "90") (fun () ->
      Alcotest.(check (float 0.1)) "reads the setting" 90.0
        (Server_startup_state.stall_timeout_sec ()));
  with_config_input name (Some "10") (fun () ->
      Alcotest.(check (float 0.1)) "clamps to 30 s min" 30.0
        (Server_startup_state.stall_timeout_sec ()));
  with_config_input name (Some "999") (fun () ->
      Alcotest.(check (float 0.1)) "clamps to 600 max" 600.0
        (Server_startup_state.stall_timeout_sec ()));
  with_config_input name None (fun () ->
      Alcotest.(check (float 0.1)) "the value this build's runtime.toml ships"
        (Shipped_runtime_toml.float Env_config_runtime.Transport.startup_stall_toml_key)
        (Server_startup_state.stall_timeout_sec ()))

let test_startup_state_json_includes_stall_limit () =
  Server_startup_state.reset ();
  let json = Server_startup_state.to_yojson () in
  let elapsed =
    match Yojson.Safe.Util.member "elapsed_sec" json with
    | `Float v -> v
    | _ -> Alcotest.failf "elapsed_sec missing or not float"
  in
  Alcotest.(check bool) "elapsed_sec present and non-negative" true
    (elapsed >= 0.0);
  let stall_limit =
    match Yojson.Safe.Util.member "stall_timeout_sec" json with
    | `Float v -> v
    | _ -> Alcotest.failf "stall_timeout_sec missing or not float"
  in
  Alcotest.(check bool) "stall_timeout_sec is positive" true
    (stall_limit > 0.0);
  let idle =
    match Yojson.Safe.Util.member "idle_sec" json with
    | `Float v -> v
    | _ -> Alcotest.failf "idle_sec missing or not float"
  in
  Alcotest.(check bool) "idle_sec is non-negative" true (idle >= 0.0);
  Alcotest.(check string) "a boot that has reported nothing is initializing"
    "initializing" (json_string_field "step" json);
  Startup_progress.enter Startup_progress.Closing_open_turns;
  Alcotest.(check string) "the step follows what the boot reported"
    "closing_open_turns"
    (json_string_field "step" (Server_startup_state.to_yojson ()));
  Server_startup_state.reset ();
  Alcotest.(check string) "a reset boot starts over" "initializing"
    (json_string_field "step" (Server_startup_state.to_yojson ()))

(* The watchdog ends a boot that went silent, not one that is slow: a boot
   that keeps reporting is waited on, and only the silence of the stall limit
   ends it. *)
let startup_verdict_to_string = function
  | Startup_progress.Settled -> "settled"
  | Startup_progress.Wait seconds -> Printf.sprintf "wait %.0f" seconds
  | Startup_progress.Stalled seconds -> Printf.sprintf "stalled %.0f" seconds

let test_startup_watchdog_ends_a_silent_boot_not_a_slow_one () =
  let verdict ~ready ~idle_seconds =
    startup_verdict_to_string
      (Startup_progress.verdict ~stall_seconds:240.0 ~ready ~idle_seconds)
  in
  Alcotest.(check string) "a boot that just reported waits the whole limit"
    "wait 240" (verdict ~ready:false ~idle_seconds:0.0);
  Alcotest.(check string) "a boot silent for part of the limit waits the rest"
    "wait 40" (verdict ~ready:false ~idle_seconds:200.0);
  Alcotest.(check string) "a boot silent for the whole limit is stalled"
    "stalled 240" (verdict ~ready:false ~idle_seconds:240.0);
  Alcotest.(check string) "a ready server is never stalled"
    "settled" (verdict ~ready:true ~idle_seconds:1000.0);
  Startup_progress.reset ();
  Unix.sleepf 0.2;
  let silent = Startup_progress.idle_seconds () in
  Alcotest.(check bool) "silence grows with the time" true (silent >= 0.1);
  Startup_progress.beat ();
  Alcotest.(check bool) "a beat ends the silence" true
    (Startup_progress.idle_seconds () < silent);
  Unix.sleepf 0.2;
  let silent = Startup_progress.idle_seconds () in
  Startup_progress.enter Startup_progress.Starting_keeper_loops;
  Alcotest.(check bool) "entering a step ends the silence" true
    (Startup_progress.idle_seconds () < silent)

let suites =
  [ ( "startup"
    , [ Alcotest.test_case "otel exporter setup failure is soft" `Quick
            test_otel_exporter_setup_failure_is_soft
      ; Alcotest.test_case "otel exporter setup is background" `Quick
            test_otel_exporter_setup_does_not_block_maintenance_wiring
      ; Alcotest.test_case "retention does not delay restored Keeper startup"
            `Quick test_retention_does_not_hold_restoration
      ; Alcotest.test_case "retention failure is isolated"
            `Quick test_retention_failure_does_not_fail_owner
      ; Alcotest.test_case "startup state json reports lazy failure" `Quick
            test_startup_state_json
      ; Alcotest.test_case
            "startup catalog degradation survives lazy activation"
            `Quick
            test_startup_state_catalog_degraded_survives_lazy_activation
      ; Alcotest.test_case
            "startup state retains concurrent lazy completions"
            `Quick
            test_startup_state_concurrent_lazy_completions_preserve_all_updates
      ; Alcotest.test_case "liveness probe is always true" `Quick
            test_startup_state_liveness
      ; Alcotest.test_case
            "startup recovery settles disk-only keeper message request"
            `Quick
            test_keeper_msg_startup_recovery_settles_disk_only_running_request
      ; Alcotest.test_case
            "lazy inventory stays blocking until explicit readiness"
            `Quick
            test_startup_state_lazy_inventory_does_not_publish_readiness
      ; Alcotest.test_case
            "pre-ready init failure cannot degrade-continue"
            `Quick
            test_startup_failure_disposition_requires_readiness_for_degraded_serving
      ; Alcotest.test_case "stall timeout setting" `Quick
            test_stall_timeout_setting
      ; Alcotest.test_case "startup json includes step and stall fields" `Quick
            test_startup_state_json_includes_stall_limit
      ; Alcotest.test_case
            "startup watchdog ends a silent boot, not a slow one" `Quick
            test_startup_watchdog_ends_a_silent_boot_not_a_slow_one
      ; Alcotest.test_case
            "autoboot failure classification is typed and exhaustive"
            `Quick
            test_autoboot_failure_classification_is_typed_and_exhaustive
      ; Alcotest.test_case
            "autoboot retry loop stops on permanent failure and scope change"
            `Quick
            test_autoboot_retry_loop_stops_on_permanent_failure_and_scope_change
      ] )
  ]
