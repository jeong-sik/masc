open Alcotest
open Masc
module Sources = Server_dashboard_snapshot_sources

let both_views shell : Server_dashboard_http_core.shell_payloads =
  { shell; shell_light = shell }

let empty_cost_obs : Server_model_metrics_stream.cost_24h_observation =
  { cost_usd = None; read_failed = false; next_change_at = None; cache_was_absent = false }

(* Calls [on_notice] for each [shell] observation the server sends. *)
let on_shell_notices ~sw on_notice =
  let id = "snapshot-sources-shell:" ^ Random_id.uuid_v7 () in
  Sse.subscribe_external ~may_read:(fun _ -> true)
    ~id ~callback:(fun event -> match event.Sse.ext_payload with
      | `Assoc fields -> (match Workspace_dataset_event.of_fields fields with
        | Ok (Dashboard_observation {topic = `Shell; scope = `Workspace}) -> on_notice ()
        | Ok (Repositories | Backlog | Verification_requests | Harness_verdicts | Goals
            | Runtime_config | Keeper_metrics _
            | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts
            | Keeper_costs | Runtime_probe | Runtime_metrics | Lanes
            | Machine_live _ | Play_room _ | Lane_addons _ | Browser_observation _
            | Keeper_oauth_attempts _ | Memory_health _ | World_memory | Play_seats | Patchbay | Candle_ledger | Candle_shop_receipts
            | Dashboard_observation _) | Error _ -> ())
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ()) ();
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id)

let test_shell_inputs_expire_after_one_publication () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () ->
        let config = Workspace.default_config base_path in
        ignore (Workspace.init config ~agent_name:None);
        let tasks json = Yojson.Safe.Util.(json |> member "counts" |> member "tasks" |> to_int) in
        let read () =
          let views = Server_dashboard_http_core.dashboard_shell_payloads config in
          let count = tasks views.shell in
          check int "both views count the same tasks" count (tasks views.shell_light);
          let scorecard json = Yojson.Safe.Util.(json |> member "scorecard_24h" |> to_assoc) in
          let fields = scorecard views.shell_light in
          let full_fields = scorecard views.shell in
          List.iter
            (fun key ->
               check bool ("both views carry the same observation of " ^ key) true
                 (List.assoc_opt key full_fields = List.assoc_opt key fields))
            [ "turns_24h"; "cost_24h_usd" ];
          List.iter
            (fun key ->
               let field = Yojson.Safe.Util.member key in
               check bool ("same " ^ key) true
                 (Yojson.Safe.equal (field views.shell) (field views.shell_light)))
            [ "groups"; "paths" ];
          List.iter (fun key ->
            check bool ("light leaves " ^ key ^ " null") true
              (List.assoc_opt key fields = Some `Null))
            ["verifications_passed_24h"; "verifications_rejected_24h"; "board_posts_24h"];
          check bool "light leaves config_resolution null" true
            (List.assoc_opt "config_resolution" (Yojson.Safe.Util.to_assoc views.shell_light)
             = Some `Null);
          count
        in
        (* Commit after the full view has decoded its backlog. An independent
           read for the light view would observe the newer task. *)
        let before = List.length (Workspace.get_tasks_safe config) in
        Workspace_backlog.invalidate_backlog_cache config;
        let committed = Atomic.make false in
        let hook = Workspace_backlog.before_backlog_cache_registration_hook in
        let previous = Atomic.exchange hook (fun () ->
          if Atomic.compare_and_set committed false true then
            ignore (Workspace.add_task config ~title:"Refresh" ~priority:1 ~description:"")) in
        let first = Fun.protect ~finally:(fun () -> Atomic.set hook previous) read in
        check bool "the write ran during the first read" true (Atomic.get committed);
        check int "the first pair uses the captured backlog" before first;
        check int "the next publication reads the new task" (before + 1) (read ());
        ignore (Workspace.add_task config ~title:"Refresh again" ~priority:1 ~description:"");
        let light = Server_dashboard_http_core.dashboard_shell_payload_json ~light:true config in
        check int "a standalone light request reads its own input" (before + 2) (tasks light)))
;;

let test_actual_writes_keep_independent_and_trailing_read_debt () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let agent_path = Filename.concat (Workspace.agents_dir config) "source-agent.json" in
        let read_agent () = if Fs_compat.file_exists agent_path then
          Yojson.Safe.from_string (Fs_compat.load_file agent_path) else `Null in
        let started, set_started = Eio.Promise.create () in
        let release, set_release = Eio.Promise.create () in
        let block = ref true and tool_reads = ref 0 in
        let shell_notices = Eio.Stream.create 2 and tool_notices = Eio.Stream.create 2 in
        let readers : Sources.For_testing.readers = {
          shell = (fun _ ->
            let observed = read_agent () in
            if !block then (
              block := false; Eio.Promise.resolve set_started (); Eio.Promise.await release);
            both_views observed);
          tools = (fun _ -> incr tool_reads;
            Dashboard_snapshot.Tools_ready (`Assoc ["read", `Int !tool_reads]));
          telemetry = (fun ~now:_ _ ->
            {Telemetry_unified.json = `Assoc []; next_change_at_unix = None; read_failed = false});
          cost_24h = (fun ~now:_ _ -> empty_cost_obs);
        } in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            let id = "snapshot-sources:" ^ Random_id.uuid_v7 () in
            Sse.subscribe_external ~may_read:(fun _ -> true)
              ~id ~callback:(fun event -> match event.Sse.ext_payload with
                | `Assoc fields -> (match Workspace_dataset_event.of_fields fields with
                  | Ok (Dashboard_observation {topic = `Tools; scope = `Workspace}) ->
                    (match Dashboard_snapshot.tools_for_config config with
                     | Some prepared -> Eio.Stream.add tool_notices prepared.json
                     | None -> fail "Tools completion preceded its component installation")
                  | Ok (Repositories | Candle_ledger | Candle_shop_receipts | Backlog | Verification_requests | Harness_verdicts | Goals
                      | Runtime_config | Keeper_metrics _
                      | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts
                      | Keeper_costs | Runtime_probe | Runtime_metrics | Lanes
                      | Machine_live _ | Play_room _ | Lane_addons _ | Browser_observation _
                      | Keeper_oauth_attempts _ | Memory_health _ | World_memory | Play_seats | Patchbay
                      | Dashboard_observation _) | Error _ -> ())
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ()) ();
            Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id);
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~on_shell_published:(fun ~scope:_ ~shell ~shell_light:_ ->
                check bool "Shell installs before canonical completion" true
                  (Option.is_some (Dashboard_snapshot.shell_for_config config));
                Eio.Stream.add shell_notices shell);
            Eio.Promise.await started;
            ignore (Eio.Stream.take tool_notices);
            check bool "a blocked Shell does not hide completed Tools" true
              (Option.is_some (Dashboard_snapshot.tools_for_config config));
            Tool_metrics.clear ();
            let after_metric = Eio.Stream.take tool_notices in
            check bool "the actual metric writer wakes Tools while Shell is blocked" true
              Yojson.Safe.Util.(after_metric |> member "read" |> to_int > 1);
            let original : Masc_domain.agent = {
              id = None; name = "source-agent"; agent_type = "review";
              status = Active; capabilities = []; current_task = None;
              session_bound_at = "2026-11-10T00:00:00Z";
              last_seen = "2026-11-10T01:00:00Z"; meta = None } in
            Workspace_agent_record.write config agent_path ~previous:None original;
            Eio.Promise.resolve set_release ();
            let rec current_shell () = match Eio.Stream.take shell_notices with
              | `Null -> current_shell ()
              | json -> check string "a committed in-flight agent write remains owed"
                  original.name Yojson.Safe.Util.(json |> member "name" |> to_string) in
            current_shell ());
          let reads_at_release = !tool_reads in
          Tool_metrics.clear ();
          check int "normal release removes the leaf subscription" reads_at_release !tool_reads;
          check bool "normal release retires the active publisher" true
            (Option.is_none (Dashboard_snapshot.current ()))))))
;;

(* A shell consumer reads the installed pair when [shell] arrives. The worker
   announces only a Shell whose answer changed, so each read here counts a
   different number of tasks.
   Trigger each source in isolation, after the initial publication. *)
let check_shell_republication trigger () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let shell_reads = Atomic.make 0 in
        let readers : Sources.For_testing.readers = {
          shell = (fun _ ->
            let read = Atomic.fetch_and_add shell_reads 1 + 1 in
            let counts = ("counts", `Assoc ["tasks", `Int read]) in
            { shell = `Assoc ["read", `Int read; counts]
            ; shell_light = `Assoc ["light_read", `Int read; counts] });
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          telemetry = (fun ~now:_ _ ->
            {Telemetry_unified.json = `Assoc []; next_change_at_unix = None; read_failed = false});
          cost_24h = (fun ~now:_ _ -> empty_cost_obs);
        } in
        (* The pair installed when the notice arrives, read in the notice
           callback and checked in the test fiber. *)
        let installed () = match Dashboard_snapshot.shell_for_config config with
          | Some (shell, shell_light) ->
            let open Yojson.Safe.Util in
            Some (shell |> member "read" |> to_int, shell_light |> member "light_read" |> to_int)
          | None -> None in
        let announced = Eio.Stream.create 8 in
        let take_read () =
          match Eio.Stream.take announced with
          | Some (read, light_read) ->
            check int "both views come from one read" read light_read;
            read
          | None -> fail "a shell notice arrived before its Shell was installed" in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            on_shell_notices ~sw (fun () -> Eio.Stream.add announced (installed ()));
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~on_shell_published:(fun ~scope:_ ~shell:_ ~shell_light:_ -> ());
            let first = take_read () in
            check bool "the first Shell is installed before its notice" true (first > 0);
            let before = Atomic.get shell_reads in
            trigger ~base_path;
            (* Nothing else rebuilds the Shell here, so the next notice is the
               one the commit caused. Without the Shell mapping it never comes
               and the timeout fails the test. *)
            let next = take_read () in
            check bool "the change rebuilds the Shell and installs it before its notice" true
              (next > before))))))
;;

let test_cost_24h_warms_independently_and_signals_shell_on_change () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let cost_started, set_cost_started = Eio.Promise.create () in
        let release_cost, set_release_cost = Eio.Promise.create () in
        let cached_cost = ref None in
        let next_cost = ref (Some 12.5) in
        let cost_reads = ref 0 in
        let shell_notices = Eio.Stream.create 4 in
        let readers : Sources.For_testing.readers = {
          shell = (fun _ ->
            both_views (`Assoc [ "cost_24h_usd", Json_util.float_opt_to_json !cached_cost ]));
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          telemetry = (fun ~now:_ _ ->
            { Telemetry_unified.json = `Assoc []
            ; next_change_at_unix = None
            ; read_failed = false
            });
          cost_24h = (fun ~now:_ _ ->
            incr cost_reads;
            if !cost_reads = 1 then (
              Eio.Promise.resolve set_cost_started ();
              Eio.Promise.await release_cost);
            let value = !next_cost in
            cached_cost := value;
            { Server_model_metrics_stream.cost_usd = value
            ; read_failed = false
            ; next_change_at = None
            ; cache_was_absent = !cost_reads = 1
            });
        } in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~on_shell_published:(fun ~scope:_ ~shell ~shell_light:_ ->
                Eio.Stream.add shell_notices shell);
            let initial_shell = Eio.Stream.take shell_notices in
            check bool "initial Shell publishes before cost_24h finishes warming" true
              (Yojson.Safe.Util.(initial_shell |> member "cost_24h_usd") = `Null);
            Eio.Promise.await cost_started;
            Eio.Promise.resolve set_release_cost ();
            let warmed_shell = Eio.Stream.take shell_notices in
            check (float 0.001) "warmed cost_24h signals Shell to republish" 12.5
              Yojson.Safe.Util.(warmed_shell |> member "cost_24h_usd" |> to_float);
            next_cost := Some 18.75;
            Workspace_dataset_event.announce Workspace_dataset_event.Runtime_metrics;
            let updated_shell = Eio.Stream.take shell_notices in
            check (float 0.001) "Runtime_metrics dataset input refreshes cost_24h and republishes Shell" 18.75
              Yojson.Safe.Util.(updated_shell |> member "cost_24h_usd" |> to_float);
            check int "cost_24h ran for initial warm and subsequent Runtime_metrics input" 2 !cost_reads)))))
;;

let test_cost_24h_retries_transient_failure_and_recovers_after_cache_eviction () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let cached_cost = ref None in
        let cost_reads = ref 0 in
        let shell_notices = Eio.Stream.create 4 in
        let readers : Sources.For_testing.readers = {
          shell = (fun _ ->
            both_views (`Assoc [ "cost_24h_usd", Json_util.float_opt_to_json !cached_cost ]));
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          telemetry = (fun ~now:_ _ ->
            { Telemetry_unified.json = `Assoc []
            ; next_change_at_unix = None
            ; read_failed = false
            });
          cost_24h = (fun ~now:_ _ ->
            incr cost_reads;
            match !cost_reads with
            | 1 ->
              { Server_model_metrics_stream.cost_usd = None
              ; read_failed = true
              ; next_change_at = None
              ; cache_was_absent = true
              }
            | 2 ->
              cached_cost := Some 9.25;
              { Server_model_metrics_stream.cost_usd = Some 9.25
              ; read_failed = false
              ; next_change_at = None
              ; cache_was_absent = true
              }
            | _ ->
              cached_cost := Some 9.25;
              { Server_model_metrics_stream.cost_usd = Some 9.25
              ; read_failed = false
              ; next_change_at = None
              ; cache_was_absent = true
              });
        } in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~on_shell_published:(fun ~scope:_ ~shell ~shell_light:_ ->
                Eio.Stream.add shell_notices shell);
            let initial_shell = Eio.Stream.take shell_notices in
            check bool "initial Shell is unaffected by first cost_24h failure" true
              (Yojson.Safe.Util.(initial_shell |> member "cost_24h_usd") = `Null);
            let recovered_shell = Eio.Stream.take shell_notices in
            check (float 0.001) "transient cost_24h read failure retries and publishes Shell" 9.25
              Yojson.Safe.Util.(recovered_shell |> member "cost_24h_usd" |> to_float);
            (* Simulate cache eviction followed by repopulation with the same spend. *)
            cached_cost := None;
            Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Model_metrics;
            let rewarmed_shell = Eio.Stream.take shell_notices in
            check (float 0.001) "cache_was_absent re-signals Shell even when spend value is unchanged" 9.25
              Yojson.Safe.Util.(rewarmed_shell |> member "cost_24h_usd" |> to_float);
            check int "cost_24h ran across failure, retry, and eviction recovery" 3 !cost_reads)))))
;;

let test_model_metrics_notify_on_24h_expiry_without_writes () =
  Eio_main.run (fun env ->
    let module Metrics = Server_model_metrics_stream in
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let request : Metrics.request = { window_minutes = 24 * 60; bucket_minutes = 60 } in
        let scope = Mcp_server.workspace_scope state in
        let window_s = Float.of_int request.window_minutes *. 60.0 in
        let clock = Eio_mock.Clock.make () in
        let initial_at = Float.floor (Time_compat.now ()) in
        let first_cutoff = initial_at +. 10.0 in
        let first_expiry = Float.succ first_cutoff in
        let keepalive_at = first_expiry +. Metrics.max_cached_staleness_s in
        let second_cutoff = first_cutoff +. Metrics.max_cached_staleness_s +. 10.0 in
        let second_expiry = Float.succ second_cutoff in
        Eio_mock.Clock.set_time clock initial_at;
        let append trace_id cutoff =
          Keeper_types_support.append_decision_record config "expiry-test"
            (`Assoc [ "ts_unix", `Float (cutoff -. window_s)
                    ; "trace_id", `String trace_id
                    ; "turn_id", `Int 1
                    ; "tool_call_count", `Int 0
                    ; "tools_used", `List []
                    ; "telemetry", `Assoc [ "model_used", `String "expiry-test-model"
                                          ; "outcome", `String "success"
                                          ; "turn_count", `Int 1
                                          ; "agent_core_turn_ordinal", `Int 0
                                          ; "usage_reported", `Bool false
                                          ; "telemetry_reported", `Bool false ] ])
        in
        append "expires-first" first_cutoff;
        append "expires-second" second_cutoff;
        let shell_release, release_shell = Eio.Promise.create () in
        let keepalive_release, release_keepalive = Eio.Promise.create () in
        let cost_reads = Eio.Stream.create 4 and notices = Eio.Stream.create 4 in
        let last_sample = ref initial_at in
        let readers : Sources.For_testing.readers = {
          shell = (fun _ -> Eio.Promise.await shell_release; both_views (`Assoc []));
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          telemetry = (fun ~now:_ _ ->
            { Telemetry_unified.json = `Assoc []; next_change_at_unix = None; read_failed = false });
          cost_24h = (fun ~now _ ->
            let obs = Metrics.observe_cost_24h_usd ~base_path ~now in
            last_sample := now;
            Eio.Stream.add cost_reads (now, obs);
            if Float.equal now keepalive_at then Eio.Promise.await keepalive_release;
            obs);
        } in
        let check_read expected_at =
          let sampled_at, (obs : Metrics.cost_24h_observation) = Eio.Stream.take cost_reads in
          check (float 0.) "warmer sampled at the supplied time" expected_at sampled_at;
          check bool "production reader succeeded" false obs.read_failed;
          check (option (float 0.)) "the rows have no reported cost" None obs.cost_usd
        in
        let check_json label expected json =
          check int label expected Yojson.Safe.Util.(json |> member "total_entries" |> to_int)
        in
        let check_snapshot label expected = function
          | Error detail -> fail detail
          | Ok (snapshot : Metrics.snapshot) ->
            check_json label expected snapshot.json
        in
        let now () = Eio.Time.now clock in
        let read_rest request =
          match Metrics.read_workspace_rest_snapshot ~scope ~request ~now:(now ()) with
          | Error detail -> fail detail
          | Ok snapshot -> snapshot
        in
        let accept_entries label expected snapshot =
          Metrics.respond_workspace_rest_snapshot ~state ~now snapshot
            ~respond:(fun json ->
              check_json label expected json;
              Http_reqd.Accepted_by_writer)
        in
        let check_entries ?(request = request) label expected =
          accept_entries label expected (read_rest request)
        in
        let early_sample = first_cutoff -. Metrics.max_cached_staleness_s -. 1.0 in
        Eio_mock.Clock.set_time clock early_sample;
        check_entries "an early REST read shows both rows" 2;
        for window_minutes = 1 to Metrics.max_cached_windows do
          check_entries ~request:{ window_minutes; bucket_minutes = 0 }
            "other REST windows fill the cursor cache" 0
        done;
        check_snapshot "rebuild the LRU-evicted cursor without recording another REST expiry" 2
          (Metrics.read_cached_snapshot ~base_path ~request ~now:early_sample);
        Eio_mock.Clock.set_time clock first_cutoff;
        check_snapshot "both rows are still included after the rebuilt cursor exceeds its TTL" 2
          (Metrics.read_cached_snapshot ~base_path ~request ~now:first_cutoff);
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            let id = "snapshot-sources:" ^ Random_id.uuid_v7 () in
            Sse.subscribe_external ~may_read:(fun _ -> true) ~id ~callback:(fun event ->
              if Metrics.is_invalidation event then Eio.Stream.add notices !last_sample) ();
            Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id);
            Sources.install ~state ~sw ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
              ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~on_shell_published:(fun ~scope:_ ~shell:_ ~shell_light:_ -> ());
            (* Pulse can read the shared window while the warmer still waits
               for Shell. A different bucket observes the same window edge. *)
            Eio_mock.Clock.set_time clock first_expiry;
            check_entries ~request:{ request with bucket_minutes = 0 }
              "a newer REST read sees one row before the warmer starts" 1;
            Eio.Promise.resolve release_shell ();
            check_read first_expiry;
            check (float 0.) "first warmer sample publishes the prior REST expiry" first_expiry
              (Eio.Stream.take notices);
            check_entries "the re-read drops the first row" 1;
            Eio_mock.Clock.set_time clock keepalive_at;
            check_read keepalive_at;
            let held_response = read_rest request in
            (* Let the keepalive read finish just after the next edge. Its
               snapshot still includes the second row. *)
            Eio_mock.Clock.set_time clock second_expiry;
            Eio.Promise.resolve release_keepalive ();
            check_read second_expiry;
            check (float 0.) "only the read past the second expiry publishes" second_expiry
              (Eio.Stream.take notices);
            check_entries "the re-read returns an empty window" 0;
            Eio.Fiber.yield ();
            check bool "the empty window has no scheduled read" false
              (Eio_mock.Clock.try_advance clock);
            Eio_mock.Clock.set_time clock keepalive_at;
            accept_entries "the held response includes the restored row" 1 held_response;
            Eio.Fiber.yield ();
            check int "the restored future edge emits no early notice" 0 (Eio.Stream.length notices);
            check int "re-arming the expiry needs no early read" 0 (Eio.Stream.length cost_reads);
            Eio_mock.Clock.set_time clock second_expiry;
            check_read second_expiry;
            check (float 0.) "the re-armed expiry publishes without a write" second_expiry
              (Eio.Stream.take notices);
            check_entries "the re-read after re-arming returns the empty window" 0;
            Eio.Fiber.yield ();
            check bool "settling the re-armed deadline leaves no periodic timer" false
              (Eio_mock.Clock.try_advance clock);
            check int "no extra model_metrics notice" 0 (Eio.Stream.length notices))))))
;;

(* Two builds from the same inputs answer [Query.dashboardShell] the same
   (RFC a-notice-names-the-read-that-changed §3.7). An answer that differs
   anyway would make every build of the Shell announce. *)
let test_same_inputs_build_the_same_answer () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () ->
        let config = Workspace.default_config base_path in
        ignore (Workspace.init config ~agent_name:None);
        ignore (Workspace.add_task config ~title:"Shown" ~priority:1 ~description:"");
        let answers () =
          let { Server_dashboard_http_core.shell; shell_light } =
            Server_dashboard_http_core.dashboard_shell_payloads config in
          Graphql_dashboard_shell.answers ~config ~shell ~shell_light in
        let first = answers () in
        let second = answers () in
        check bool "the two builds answer the same" true
          (Graphql_dashboard_shell.equal_answers first second)))
;;

(* The Shell worker announces [shell] only for a Shell whose answer to
   [Query.dashboardShell] differs from the last one it announced. The build
   time, the projection diagnostics and the runtime's open file counts change
   on every build; the query answers none of them. *)
let test_a_shell_that_says_nothing_new_is_not_announced () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let builds = Atomic.make 0 and says = Atomic.make 1 in
        let view () =
          let build = Atomic.fetch_and_add builds 1 + 1 in
          `Assoc
            [ "generated_at", `String (string_of_int build)
            ; "projection_diagnostics", `Assoc [ "build_ms", `Int build ]
            ; "runtime_resolution", `Assoc [ "fd_accountant", `Assoc [ "fd_open", `Int build ] ]
            ; "counts", `Assoc [ "tasks", `Int (Atomic.get says) ] ] in
        let readers : Sources.For_testing.readers = {
          shell = (fun _ -> { shell = view (); shell_light = view () });
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          telemetry = (fun ~now:_ _ ->
            {Telemetry_unified.json = `Assoc []; next_change_at_unix = None; read_failed = false});
          cost_24h = (fun ~now:_ _ -> empty_cost_obs);
        } in
        let published = Eio.Stream.create 8 and announced = Eio.Stream.create 8 in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            on_shell_notices ~sw (fun () -> Eio.Stream.add announced ());
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~on_shell_published:(fun ~scope:_ ~shell:_ ~shell_light:_ ->
                Eio.Stream.add published ());
            Eio.Stream.take published;
            Eio.Stream.take announced;
            (* The worker publishes, then announces, without yielding between
               them: once the publication is seen, its notice is sent or not. *)
            let build_again () =
              Workspace_dataset_event.announce Workspace_dataset_event.Backlog;
              Eio.Stream.take published in
            build_again ();
            check int "a Shell that says the same is not announced" 0
              (Eio.Stream.length announced);
            Atomic.set says 2;
            build_again ();
            check int "a Shell that says something new is announced" 1
              (Eio.Stream.length announced))))))
;;

(* A notice that does not go out leaves no last value: a reader may read the
   value all the same, so the next offer announces whatever its value (RFC
   a-notice-names-the-read-that-changed §3.7). *)
let test_a_notice_that_does_not_go_out_is_sent_again () =
  let last = Last_announced.create ~equal:Int.equal () in
  let refuse = ref true and sent = ref [] in
  let offer value =
    Last_announced.offer last value ~publish:ignore ~announce:(fun () ->
      if !refuse then (refuse := false; Error (Failure "the stream refused"))
      else (sent := value :: !sent; Ok ())) in
  let outcome = function
    | Last_announced.Announced -> "announced"
    | Unchanged -> "unchanged"
    | Not_sent _ -> "not sent" in
  check string "the first notice fails" "not sent" (outcome (offer 1));
  check string "the same value goes out on the next offer" "announced" (outcome (offer 1));
  check string "then it is the last value" "unchanged" (outcome (offer 1));
  refuse := true;
  check string "the notice for a new value fails" "not sent" (outcome (offer 2));
  check string "going back to the announced value announces it" "announced"
    (outcome (offer 1));
  let refused = Failure "the cache refused" in
  (match
     Last_announced.offer last 3 ~publish:(fun () -> raise refused)
       ~announce:(fun () -> fail "announced after a failed publication")
   with
   | _ -> fail "the publication exception was lost"
   | exception exn when exn == refused -> ());
  check string "a value that was published in part leaves no last value" "announced"
    (outcome (offer 1));
  check (list int) "the notices that went out" [ 1; 1; 1 ] !sent
;;

let () = run "dashboard snapshot sources" ["production input", [
  test_case "full and light inputs expire after one publication" `Quick
    test_shell_inputs_expire_after_one_publication;
  test_case "actual writers, independent components and in-flight debt" `Quick
    test_actual_writes_keep_independent_and_trailing_read_debt;
  test_case "a backlog announcement alone republishes the Shell" `Quick
    (check_shell_republication (fun ~base_path:_ ->
       Workspace_dataset_event.announce Workspace_dataset_event.Backlog));
  test_case "cost_24h warms independently and signals Shell on change" `Quick
    test_cost_24h_warms_independently_and_signals_shell_on_change;
  test_case "cost_24h retries transient failure and recovers after cache eviction" `Quick
    test_cost_24h_retries_transient_failure_and_recovers_after_cache_eviction;
  test_case "model_metrics notifies on 24h expiry without writes or cost changes" `Quick
    test_model_metrics_notify_on_24h_expiry_without_writes;
  test_case "the same inputs build the same Shell answer" `Quick
    test_same_inputs_build_the_same_answer;
  test_case "a Shell that says nothing new is not announced" `Quick
    test_a_shell_that_says_nothing_new_is_not_announced;
  test_case "a notice that does not go out is sent again" `Quick
    test_a_notice_that_does_not_go_out_is_sent_again]]
