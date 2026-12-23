open Alcotest
open Masc
module Sources = Server_dashboard_snapshot_sources

let empty_cost_obs : Server_model_metrics_stream.cost_24h_observation =
  { cost_usd = None; read_failed = false; next_change_at = None; cache_was_absent = false }

(* Calls [on_notice] for each workspace notice of [topic] the server sends. *)
let on_topic_notices ~sw topic on_notice =
  let id = "snapshot-sources:" ^ Random_id.uuid_v7 () in
  Sse.subscribe_external ~may_read:(fun _ -> true)
    ~id ~callback:(fun event -> match event.Sse.ext_payload with
      | `Assoc fields -> (match Workspace_dataset_event.of_fields fields with
        | Ok (Dashboard_observation {topic = sent; scope = `Workspace}) when sent = topic ->
          on_notice ()
        | Ok (Repositories | Backlog | Verification_requests | Harness_verdicts | Goals
            | Runtime_config | Keeper_metrics _
            | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts
            | Keeper_costs | Runtime_probe | Runtime_metrics | Lanes
            | Machine_live _ | Play_room _ | Lane_addons _ | Browser_observation _
            | Keeper_oauth_attempts _ | Memory_health _ | World_memory | Play_seats | Patchbay | Candle_ledger | Candle_shop_receipts
            | Dashboard_observation _) | Error _ -> ())
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ()) ();
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id)

let test_a_blocked_cost_scan_does_not_hold_tools () =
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
        let started, set_started = Eio.Promise.create () in
        let release, set_release = Eio.Promise.create () in
        let block = ref true and tool_reads = ref 0 in
        let tool_notices = Eio.Stream.create 2 in
        let readers : Sources.For_testing.readers = {
          tools = (fun _ -> incr tool_reads;
            Dashboard_snapshot.Tools_ready (`Assoc ["read", `Int !tool_reads]));
          cost_24h = (fun ~now:_ _ ->
            if !block then (
              block := false; Eio.Promise.resolve set_started (); Eio.Promise.await release);
            empty_cost_obs);
        } in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            on_topic_notices ~sw `Tools (fun () ->
              match Dashboard_snapshot.tools_for_config config with
              | Some prepared -> Eio.Stream.add tool_notices prepared.json
              | None -> fail "Tools completion preceded its component installation");
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env);
            Eio.Promise.await started;
            ignore (Eio.Stream.take tool_notices);
            Tool_metrics.clear ();
            let after_metric = Eio.Stream.take tool_notices in
            check bool "the actual metric writer wakes Tools while the cost scan runs" true
              Yojson.Safe.Util.(after_metric |> member "read" |> to_int > 1);
            Eio.Promise.resolve set_release ());
          let reads_at_release = !tool_reads in
          Tool_metrics.clear ();
          check int "normal release removes the leaf subscription" reads_at_release !tool_reads;
          check bool "normal release retires the active publisher" true
            (Option.is_none (Dashboard_snapshot.tools ()))))))
;;

let test_a_changed_cost_24h_announces_the_shell () =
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
        let next_cost = ref (Some 12.5) in
        let read_cost = ref None in
        let cost_reads = ref 0 in
        let shell_notices = Eio.Stream.create 4 in
        let readers : Sources.For_testing.readers = {
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          cost_24h = (fun ~now:_ _ ->
            incr cost_reads;
            read_cost := !next_cost;
            { Server_model_metrics_stream.cost_usd = !next_cost
            ; read_failed = false
            ; next_change_at = None
            ; cache_was_absent = !cost_reads = 1
            });
        } in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            on_topic_notices ~sw `Shell (fun () -> Eio.Stream.add shell_notices !read_cost);
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env);
            check (option (float 0.001)) "the first cost announces the Shell" (Some 12.5)
              (Eio.Stream.take shell_notices);
            next_cost := Some 18.75;
            Workspace_dataset_event.announce Workspace_dataset_event.Runtime_metrics;
            check (option (float 0.001)) "a Runtime_metrics input that moves the cost announces it again"
              (Some 18.75) (Eio.Stream.take shell_notices);
            check int "one scan for the first read and one for the input" 2 !cost_reads)))))
;;

let test_cost_24h_retries_a_transient_failure () =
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
        let read_cost = ref None in
        let cost_reads = ref 0 in
        let shell_notices = Eio.Stream.create 4 in
        let readers : Sources.For_testing.readers = {
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          cost_24h = (fun ~now:_ _ ->
            incr cost_reads;
            match !cost_reads with
            | 1 ->
              { Server_model_metrics_stream.cost_usd = None
              ; read_failed = true
              ; next_change_at = None
              ; cache_was_absent = true
              }
            | _ ->
              read_cost := Some 9.25;
              { Server_model_metrics_stream.cost_usd = Some 9.25
              ; read_failed = false
              ; next_change_at = None
              ; cache_was_absent = true
              });
        } in
        Sources.For_testing.with_readers readers (fun () ->
          Eio.Switch.run (fun sw ->
            on_topic_notices ~sw `Shell (fun () -> Eio.Stream.add shell_notices !read_cost);
            Sources.install ~state ~sw ~clock:(Eio.Stdenv.clock env)
              ~mono_clock:(Eio.Stdenv.mono_clock env);
            check (option (float 0.001)) "only the scan that succeeds announces the Shell"
              (Some 9.25) (Eio.Stream.take shell_notices);
            check int "cost_24h ran across failure and retry" 2 !cost_reads)))))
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
        let first_scan_release, release_first_scan = Eio.Promise.create () in
        let keepalive_release, release_keepalive = Eio.Promise.create () in
        let cost_reads = Eio.Stream.create 4 and notices = Eio.Stream.create 4 in
        let last_sample = ref initial_at in
        let readers : Sources.For_testing.readers = {
          tools = (fun _ -> Dashboard_snapshot.Tools_ready (`Assoc []));
          cost_24h = (fun ~now _ ->
            Eio.Promise.await first_scan_release;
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
              ~mono_clock:(Eio.Stdenv.mono_clock env);
            (* Pulse can read the shared window while the first scan still
               runs. A different bucket observes the same window edge. *)
            Eio_mock.Clock.set_time clock first_expiry;
            check_entries ~request:{ request with bucket_minutes = 0 }
              "a newer REST read sees one row before the warmer starts" 1;
            Eio.Promise.resolve release_first_scan ();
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

let () = run "dashboard snapshot sources" ["production input", [
  test_case "a blocked cost scan does not hold Tools" `Quick
    test_a_blocked_cost_scan_does_not_hold_tools;
  test_case "a changed cost_24h announces the Shell" `Quick
    test_a_changed_cost_24h_announces_the_shell;
  test_case "cost_24h retries a transient failure" `Quick
    test_cost_24h_retries_a_transient_failure;
  test_case "model_metrics notifies on 24h expiry without writes or cost changes" `Quick
    test_model_metrics_notify_on_24h_expiry_without_writes]]
