open Alcotest
open Masc
module Refresh = Server_cost_24h_refresh

(* Calls [on_notice] for each workspace notice of [topic] the server sends. *)
let on_topic_notices ~sw topic on_notice =
  let id = "cost-24h:" ^ Random_id.uuid_v7 () in
  Sse.subscribe_external ~may_read:(fun _ -> true)
    ~id ~callback:(fun event -> match event.Sse.ext_payload with
      | `Assoc fields -> (match Workspace_dataset_event.of_fields fields with
        | Ok (Dashboard_observation {topic = sent; scope = `Workspace}) when sent = topic ->
          on_notice ()
        | Ok (Repositories | Backlog | Verification_requests | Harness_verdicts | Goals
            | Runtime_config | Keeper_metrics _
            | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts
            | Keeper_costs | Runtime_metrics
            | Machine_live _ | Play_room _ | Lane_addons _ | Lane_addon_declarations | Browser_observation _
            | Keeper_oauth_attempts _ | Memory_health _ | Memory_sources | World_memory | Play_seats | Patchbay | Candle_ledger | Candle_shop_receipts
            | Dashboard_observation _) | Error _ -> ())
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ()) ();
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id)

let test_a_changed_cost_24h_announces_the_shell () =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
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
        let reader ~now:_ _ =
          incr cost_reads;
          read_cost := !next_cost;
          { Server_model_metrics_stream.cost_usd = !next_cost
          ; read_failed = false
          ; next_change_at = None
          ; cache_was_absent = !cost_reads = 1
          }
        in
        Refresh.For_testing.with_reader reader (fun () ->
          Eio.Switch.run (fun sw ->
            on_topic_notices ~sw `Shell (fun () -> Eio.Stream.add shell_notices !read_cost);
            Refresh.install ~config ~sw ~clock:(Eio.Stdenv.clock env);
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
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let read_cost = ref None in
        let cost_reads = ref 0 in
        let shell_notices = Eio.Stream.create 4 in
        let reader ~now:_ _ =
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
            }
        in
        Refresh.For_testing.with_reader reader (fun () ->
          Eio.Switch.run (fun sw ->
            on_topic_notices ~sw `Shell (fun () -> Eio.Stream.add shell_notices !read_cost);
            Refresh.install ~config ~sw ~clock:(Eio.Stdenv.clock env);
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
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        let config = Mcp_server.workspace_config state in
        ignore (Workspace.init config ~agent_name:None);
        let window_s = 24.0 *. 60.0 *. 60.0 in
        let clock = Eio_mock.Clock.make () in
        let initial_at = Float.floor (Time_compat.now ()) in
        let cutoff = initial_at +. 1.0 in
        let expiry = Float.succ cutoff in
        Eio_mock.Clock.set_time clock initial_at;
        Keeper_types_support.append_decision_record config "expiry-test"
          (`Assoc [ "ts_unix", `Float (cutoff -. window_s)
                  ; "trace_id", `String "expires"
                  ; "turn_id", `Int 1
                  ; "tool_call_count", `Int 0
                  ; "tools_used", `List []
                  ; "telemetry", `Assoc [ "model_used", `String "expiry-test-model"
                                        ; "outcome", `String "success"
                                        ; "turn_count", `Int 1
                                        ; "agent_core_turn_ordinal", `Int 0
                                        ; "usage_reported", `Bool false
                                        ; "telemetry_reported", `Bool false ] ]);
        let reads = Eio.Stream.create 4 and notices = Eio.Stream.create 4 in
        let last_sample = ref initial_at in
        let reader ~now _ =
          let obs = Metrics.observe_cost_24h_usd ~base_path ~now in
          last_sample := now;
          Eio.Stream.add reads (now, obs);
          obs
        in
        let check_read label expected_at next_change_at =
          let sampled_at, (obs : Metrics.cost_24h_observation) = Eio.Stream.take reads in
          check (float 0.) (label ^ ": the time it sampled") expected_at sampled_at;
          check bool (label ^ ": the read succeeded") false obs.read_failed;
          check (option (float 0.)) (label ^ ": no row reports a cost") None obs.cost_usd;
          check (option (float 0.)) (label ^ ": the next change") next_change_at obs.next_change_at
        in
        Refresh.For_testing.with_reader reader (fun () ->
          Eio.Switch.run (fun sw ->
            on_topic_notices ~sw `Model_metrics (fun () -> Eio.Stream.add notices !last_sample);
            Refresh.install ~config ~sw ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t);
            check_read "the first read" initial_at (Some expiry);
            Eio.Fiber.yield ();
            Eio_mock.Clock.set_time clock expiry;
            check_read "the read at the expiry" expiry None;
            check (float 0.) "only the read past the expiry announces" expiry
              (Eio.Stream.take notices);
            Eio.Fiber.yield ();
            check bool "the empty window has no scheduled read" false
              (Eio_mock.Clock.try_advance clock);
            check int "one expiry, one announcement" 0 (Eio.Stream.length notices))))))
;;

let () = run "24h cost refresh" ["production input", [
  test_case "a changed cost_24h announces the Shell" `Quick
    test_a_changed_cost_24h_announces_the_shell;
  test_case "cost_24h retries a transient failure" `Quick
    test_cost_24h_retries_a_transient_failure;
  test_case "model_metrics notifies on 24h expiry without writes or cost changes" `Quick
    test_model_metrics_notify_on_24h_expiry_without_writes]]
