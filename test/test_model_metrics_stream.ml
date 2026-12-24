module Stream = Server_model_metrics_stream
module Kept = Model_inference_metrics_kept
open Yojson.Safe.Util

let request : Stream.request = { window_minutes = 60; bucket_minutes = 5 }
let row ~id ~at = `Assoc [
  "ts_unix", `Float at; "trace_id", `String id; "turn_id", `Int 1;
  "tool_call_count", `Int 0; "tools_used", `List [];
  "telemetry", `Assoc ["model_used", `String "internal-model";
    "outcome", `String "success"; "turn_count", `Int 1; "agent_core_turn_ordinal", `Int 0;
    "usage_reported", `Bool false; "telemetry_reported", `Bool false]]

let with_workspace f =
  let base_path = Filename.temp_dir "model-query-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let config = Masc.Workspace.default_config base_path in
    let directory = Common.keepers_runtime_dir_of_base ~base_path in
    Fs_compat.mkdir_p directory;
    f config)

let append config json = Masc.Keeper_types_support.append_decision_record config "query" json
let read config ?(query = request) ~now kept =
  let next, result = Stream.read_snapshot ~base_path:config.Masc.Workspace.base_path ~request:query ~now kept in
  match result with Ok snapshot -> next, snapshot | Error error -> Alcotest.fail error
let count snapshot = snapshot.Stream.json |> member "total_entries" |> to_int

let event topic =
  let payload = { Sse_event.Types.topic; scope = `Workspace } in
  let fields = Sse_event.dashboard_observation_changed_payload_to_json payload |> to_assoc in
  { Masc.Sse.ext_frame = "";
    ext_payload = `Assoc (["type", `String Masc.Workspace_dataset_event.event_type;
      "dataset", `String "dashboard_observation"] @ fields);
    ext_event_id = 1;
    ext_about = Masc.Sse.About.Workspace }

let test_cold_and_subsequent_direct_reads () = with_workspace (fun config ->
  let now = Unix.gettimeofday () in
  append config (row ~id:"first" ~at:(now -. 20.));
  let kept, first = read config ~now Kept.empty in
  Alcotest.(check int) "cold query answers its actual row, without pending cache" 1 (count first);
  Alcotest.(check bool) "no asynchronous cache metadata" true (first.json |> member "cache" = `Null);
  Alcotest.(check string) "cost-store status is answered in first frame" "available"
    (first.json |> member "cost_ledger_read" |> member "state" |> to_string);
  append config (row ~id:"second" ~at:(now -. 10.));
  let _, continued = read config ~now kept in
  let _, rest = read config ~now Kept.empty in
  Alcotest.(check int) "stream reads late committed append inside former TTL" 2 (count continued);
  Alcotest.(check string) "REST and native snapshots share the same direct aggregate"
    (Yojson.Safe.to_string rest.json) (Yojson.Safe.to_string continued.json);
  let metric = continued.json |> member "models" |> to_list |> List.hd in
  Alcotest.(check bool) "missing input usage stays unknown" true (metric |> member "total_input_tokens" = `Null);
  Alcotest.(check bool) "missing cost stays unknown" true (metric |> member "total_cost_usd" = `Null))

let test_row_deadline_and_empty_bucket () = with_workspace (fun config ->
  let now = Unix.gettimeofday () in
  let at = now -. 3600. +. 10. in
  append config (row ~id:"expiry" ~at);
  let kept, first = read config ~now Kept.empty in
  let deadline = Option.get first.next_change_at in
  Alcotest.(check (float 0.)) "actual 60-minute query deadline" (Float.succ (at +. 3600.)) deadline;
  let _, at_cutoff = read config ~now:(Float.pred deadline) kept in
  Alcotest.(check int) "row included at exact lower cutoff" 1 (count at_cutoff);
  let _, after = read config ~now:deadline kept in
  Alcotest.(check int) "row expires without another write" 0 (count after);
  Alcotest.(check (option (float 0.))) "empty bucket has no advancing label timer" None after.next_change_at;
  let _, shorter = read config ~query:{ request with window_minutes = 15 } ~now Kept.empty in
  Alcotest.(check int) "a distinct query has its own window" 0 (count shorter))

let test_cost_diagnostics_have_only_semantic_day_deadline () = with_workspace (fun config ->
  let now = Unix.gettimeofday () in
  let store = Cost_ledger.store_of_base_path ~base_path:config.Masc.Workspace.base_path in
  Dated_jsonl.append store (`Assoc []);
  Dated_jsonl.close store;
  let kept, first = read config ~now Kept.empty in
  let violations snapshot = snapshot.Stream.json |> member "cost_ledger_read"
    |> member "schema_violation_rows" |> to_int in
  Alcotest.(check int) "timeless invalid cost row is reported" 1 (violations first);
  let day = Dated_jsonl_kept_days.day_of now in
  let expected = day.starts_at +. Dated_jsonl_kept_days.seconds_per_day +. 3600. in
  Alcotest.(check (option (float 0.))) "diagnostic leaves when its actual file leaves the range"
    (Some expected) first.next_change_at;
  let _, after = read config ~now:expected kept in
  Alcotest.(check int) "expired file no longer contributes diagnostics" 0 (violations after);
  Alcotest.(check (option (float 0.))) "no remaining semantic deadline" None after.next_change_at)

let test_empty_cost_file_does_not_make_a_clock_deadline () = with_workspace (fun config ->
  let now = Unix.gettimeofday () in
  let store = Cost_ledger.store_of_base_path ~base_path:config.Masc.Workspace.base_path in
  Dated_jsonl.append store (`Assoc []);
  Dated_jsonl.close store;
  let date = (Dated_jsonl_kept_days.day_of now).date in
  let paths = match Dated_jsonl.range_day_file_paths_result store ~since:date ~until:date with
    | Ok paths -> paths | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error) in
  List.iter (fun path -> Out_channel.with_open_bin path (fun _ -> ())) paths;
  let _, snapshot = read config ~now Kept.empty in
  Alcotest.(check int) "empty existing cost file answers an empty aggregate" 0 (count snapshot);
  Alcotest.(check (option (float 0.))) "empty file departure cannot change the answer" None snapshot.next_change_at)

let test_subscribe_read_and_retirement () = with_workspace (fun config ->
  let now = Unix.gettimeofday () in
  let id = "test-model-query-debt" in
  let owed = ref false in
  Fun.protect ~finally:(fun () -> Masc.Sse.unsubscribe_external id) (fun () ->
    Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
      ~callback:(fun event -> if Stream.is_invalidation event then owed := true) ();
    let kept, initial = read config ~now Kept.empty in
    append config (row ~id:"after-first-read" ~at:now);
    Masc.Workspace_dataset_event.announce_dashboard_observation
      ~scope:`Workspace `Model_metrics;
    Alcotest.(check int) "initial read was actually empty" 0 (count initial);
    Alcotest.(check bool) "commit after the initial read retains trailing debt" true !owed;
    let _, latest = read config ~now kept in
    Alcotest.(check int) "trailing actual reader sees that commit" 1 (count latest);
    owed := false;
    Masc.Sse.unsubscribe_external id;
    Masc.Workspace_dataset_event.announce_dashboard_observation
      ~scope:`Workspace `Model_metrics;
    Alcotest.(check bool) "retired query receives no work" false !owed))

let test_late_rest_admission_notifies_expiry ~warmer_had_deadline () =
  with_workspace (fun config ->
    Masc_test_deps.ensure_rng_initialized ();
    let base_path = config.Masc.Workspace.base_path in
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    let scope = Masc.Mcp_server.workspace_scope state in
    let request : Stream.request = { window_minutes = 24 * 60; bucket_minutes = 60 } in
    let cutoff = Float.floor (Unix.gettimeofday ()) in
    let at = cutoff -. (Float.of_int request.window_minutes *. 60.0) in
    let expiry = Float.succ cutoff in
    append config (row ~id:"late-response" ~at);
    let read_rest now =
      match Stream.read_workspace_rest_snapshot ~scope ~request ~now with
      | Ok snapshot -> snapshot
      | Error error -> Alcotest.fail error
    in
    let held = read_rest cutoff in
    let warmed = Stream.observe_cost_24h_usd ~base_path ~now:expiry in
    Alcotest.(check bool) "warmer successfully read the empty window" false warmed.read_failed;
    Alcotest.(check (option (float 0.))) "empty window has no next expiry" None warmed.next_change_at;
    let previous_warmer_deadline = if warmer_had_deadline then Some expiry else None in
    let notice_due = Masc.Mcp_server.settle_model_metrics_24h_deadlines scope
        ~now:expiry ~previous_warmer_deadline in
    Alcotest.(check bool) "only a known edge produced a warmer notice" warmer_had_deadline notice_due;
    let notices = ref [] in
    let accepted_body = ref None in
    let id = "test-late-model-metrics-response" in
    Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
      ~callback:(fun event ->
        if Stream.is_invalidation event then notices := !accepted_body :: !notices) ();
    Fun.protect ~finally:(fun () -> Masc.Sse.unsubscribe_external id) (fun () ->
      let now () = expiry in
      Stream.respond_workspace_rest_snapshot ~state ~now held
        ~respond:(fun _ -> Masc.Http_reqd.Rejected_by_writer);
      Alcotest.(check (list (option int))) "a refused response does not emit a notice" [] !notices;
      let accept json =
        accepted_body := Some (json |> member "total_entries" |> to_int);
        Masc.Http_reqd.Accepted_by_writer
      in
      Stream.respond_workspace_rest_snapshot ~state ~now ~respond:accept held;
      Alcotest.(check (list (option int))) "one notice follows acceptance of the old response"
        [ Some 1 ] !notices;
      Stream.respond_workspace_rest_snapshot ~state ~now ~respond:accept (read_rest expiry);
      Alcotest.(check (option int)) "the follow-up reads the empty window" (Some 0) !accepted_body;
      Alcotest.(check (list (option int))) "the fresh response adds no notice" [ Some 1 ] !notices))

let test_cached_snapshot_reuses_kept_and_caps_windows () = with_workspace (fun config ->
  let now = Unix.gettimeofday () in
  let base_path = config.Masc.Workspace.base_path in
  let read_cached query =
    match Stream.read_cached_snapshot ~base_path ~request:query ~now with
    | Ok snapshot -> snapshot
    | Error error -> Alcotest.fail error
  in
  append config (row ~id:"cached-first" ~at:(now -. 30.));
  let first = read_cached request in
  Alcotest.(check int) "cold cached snapshot reads committed row" 1 (count first);
  append config (row ~id:"cached-second" ~at:(now -. 10.));
  let second = read_cached { request with bucket_minutes = 0 } in
  Alcotest.(check int) "shared window cursor folds appended row across bucket variants" 2 (count second);
  for w = 1 to Stream.max_cached_windows + 2 do
    let snap = read_cached { window_minutes = w * 10; bucket_minutes = 0 } in
    Alcotest.(check int) "distinct window after LRU rotation answers exact count" 2 (count snap)
  done;
  let after_ttl = now +. Stream.max_cached_staleness_s +. 1.0 in
  append config (row ~id:"cached-after-ttl" ~at:(after_ttl -. 5.));
  match Stream.read_cached_snapshot ~base_path ~request:{ window_minutes = 60; bucket_minutes = 0 } ~now:after_ttl with
  | Ok refreshed ->
    Alcotest.(check int) "stale cached entry refreshes cleanly after TTL expiry" 3 (count refreshed)
  | Error error -> Alcotest.fail error)

let test_observe_cost_24h_preserves_cached_cost_on_transient_failure () =
  with_workspace (fun config ->
    let now = Unix.gettimeofday () in
    let base_path = config.Masc.Workspace.base_path in
    let cost_row =
      `Assoc
        [ "ts_unix", `Float (now -. 30.0)
        ; "trace_id", `String "cost-obs-1"
        ; "turn_id", `Int 1
        ; "tool_call_count", `Int 0
        ; "tools_used", `List []
        ; ( "telemetry"
          , `Assoc
              [ "model_used", `String "internal-model"
              ; "outcome", `String "success"
              ; "turn_count", `Int 1
              ; "agent_core_turn_ordinal", `Int 0
              ; "usage_reported", `Bool true
              ; "telemetry_reported", `Bool false
              ; "cost_usd", `Float 2.5
              ] )
        ]
    in
    append config cost_row;
    let first = Stream.observe_cost_24h_usd ~base_path ~now in
    Alcotest.(check bool) "cold observation reports cache_was_absent" true first.cache_was_absent;
    Alcotest.(check bool) "cold observation succeeds" false first.read_failed;
    Alcotest.(check (option (float 0.001))) "cold observation computes cost" (Some 2.5) first.cost_usd;
    Alcotest.(check bool) "cold observation reports window edge" true (Option.is_some first.next_change_at);
    let second = Stream.observe_cost_24h_usd ~base_path ~now in
    Alcotest.(check bool) "warm observation reports cache hit" false second.cache_was_absent;
    Alcotest.(check bool) "warm observation succeeds" false second.read_failed;
    let broken_path =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) "broken.decisions.jsonl"
    in
    Unix.mkdir broken_path 0o700;
    Fun.protect
      ~finally:(fun () -> if Sys.file_exists broken_path then Unix.rmdir broken_path)
      (fun () ->
         let failed = Stream.observe_cost_24h_usd ~base_path ~now:(now +. 60.0) in
         Alcotest.(check bool) "unreadable decision file sets read_failed" true failed.read_failed;
         Alcotest.(check (option (float 0.001)))
           "transient read failure preserves last cached 24h cost"
           (Some 2.5)
           (Cost_24h_cache.peek ~base_path ~now:(now +. 60.0));
         let past_ttl = now +. Stream.max_cached_staleness_s +. 1.0 in
         let failed_late = Stream.observe_cost_24h_usd ~base_path ~now:past_ttl in
         Alcotest.(check bool) "sustained failure still sets read_failed" true failed_late.read_failed;
         Alcotest.(check bool)
           "sustained failure does not refresh staleness TTL"
           true
           (Option.is_none (Cost_24h_cache.peek ~base_path ~now:past_ttl)));
    let after_expiry = now +. Stream.max_cached_staleness_s +. 2.0 in
    let recovered = Stream.observe_cost_24h_usd ~base_path ~now:after_expiry in
    Alcotest.(check bool) "recovery after expiry sees cache_was_absent" true recovered.cache_was_absent;
    Alcotest.(check bool) "recovery clears read_failed" false recovered.read_failed;
    Alcotest.(check (option (float 0.001))) "recovery returns live cost" (Some 2.5) recovered.cost_usd)

let test_typed_query_and_invalidation () =
  let parse target = Stream.request (Httpun.Request.create `GET target) in
  Alcotest.(check bool) "zero/negative windows refused" true
    (Result.is_error (parse "/?window=0") && Result.is_error (parse "/?window=-1"));
  Alcotest.(check bool) "7-day max window accepted" true
    (Result.is_ok (parse "/?window=60")
     && Result.is_ok (parse "/?window=1440")
     && Result.is_ok (parse (Printf.sprintf "/?window=%d" Stream.max_window_minutes)));
  Alcotest.(check bool) "unbounded window above max refused" true
    (Result.is_error (parse (Printf.sprintf "/?window=%d" (Stream.max_window_minutes + 1))));
  Alcotest.(check bool) "malformed query refused" true (Result.is_error (parse "/?bucket_min=NaN"));
  (* The GraphQL field holds the two integers already and applies the same bounds. *)
  let ints ~window_minutes ~bucket_minutes = Stream.request_of_ints ~window_minutes ~bucket_minutes in
  Alcotest.(check bool) "the bounds of the query parameters hold for held integers" true
    (Result.is_error (ints ~window_minutes:0 ~bucket_minutes:0)
     && Result.is_error (ints ~window_minutes:(Stream.max_window_minutes + 1) ~bucket_minutes:0)
     && Result.is_error (ints ~window_minutes:60 ~bucket_minutes:(-1))
     && Result.is_ok (ints ~window_minutes:1 ~bucket_minutes:0)
     && Result.is_ok (ints ~window_minutes:Stream.max_window_minutes ~bucket_minutes:60));
  (match ints ~window_minutes:60 ~bucket_minutes:(-1) with
   | Error msg ->
     Alcotest.(check string) "a refused bucket width names no query parameter"
       "bucket width must be a non-negative number of minutes" msg
   | Ok _ -> Alcotest.fail "a negative bucket width must be refused");
  Alcotest.(check bool) "model input wakes model query" true (Stream.is_invalidation (event `Model_metrics));
  Alcotest.(check bool) "unrelated input does no aggregate work" false (Stream.is_invalidation (event `Logs))

let with_read_pool env ~domain_count f =
  Eio.Switch.run (fun sw ->
    let read = Domain_pool.create ~sw ~domain_count (Eio.Stdenv.domain_mgr env) in
    Domain_pool_ref.clear_for_tests ();
    Domain_pool_ref.set_read read;
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
      Executor_pool_ref.For_testing.with_read_pool (Domain_pool.executor_pool read) (fun () ->
        f sw read)))
;;

let occupy_pool_worker sw pool =
  let occupied, signal_occupied = Eio.Promise.create () in
  let release, signal_release = Eio.Promise.create () in
  let blocker =
    Eio.Executor_pool.submit_fork ~sw (Domain_pool.executor_pool pool) ~weight:1.0
      (fun () ->
        Eio.Promise.resolve signal_occupied ();
        Eio.Promise.await release)
  in
  Eio.Promise.await occupied;
  fun () ->
    Eio.Promise.resolve signal_release ();
    ignore (Eio.Promise.await_exn blocker)
;;

let test_queued_runtime_and_model_metrics_share_one_scan_and_stay_fresh env () =
  with_workspace (fun config ->
    Kept.For_testing.reset_shared ();
    let base_path = config.Masc.Workspace.base_path in
    let now = Unix.gettimeofday () in
    append config (row ~id:"shared-1" ~at:(now -. 20.0));
    let scans = Atomic.make 0 in
    with_read_pool env ~domain_count:1 (fun sw read_pool ->
      let release_blocker = occupy_pool_worker sw read_pool in
      Kept.For_testing.with_refresh_hook
        (fun ~base_path:path ~window_minutes ->
           if String.equal path base_path && window_minutes = 1440
           then Atomic.incr scans)
        (fun () ->
           let rt_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Masc.Runtime_metrics_history.read_now ~base_path))
           in
           let mm_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Stream.models_metrics_view ~base_path ~window_minutes:1440 ~bucket_minutes:60))
           in
           Eio.Fiber.yield ();
           release_blocker ();
           let rt_json = Eio.Promise.await_exn rt_p in
           let mm_agg =
             match Eio.Promise.await_exn mm_p with
             | Ok agg -> agg
             | Error detail -> Alcotest.fail detail
           in
           Alcotest.(check int)
             "queued Runtime_metrics_history and models_metrics_view share one cold scan"
             1 (Atomic.get scans);
           Alcotest.(check string) "runtime history is ready" "ready"
             (rt_json |> member "state" |> to_string);
           Alcotest.(check int) "runtime history sees initial row" 1
             (rt_json |> member "unattributed_entries" |> to_int);
           Alcotest.(check int) "modelsMetrics sees initial row" 1
             mm_agg.Model_inference_metrics.total_entries;
           append config (row ~id:"shared-2" ~at:(Unix.gettimeofday ()));
           let fresh_rt =
             Pool_lane.with_read (fun () ->
               Masc.Runtime_metrics_history.read_now ~base_path)
           in
           Alcotest.(check int) "fresh append is reflected immediately" 2
             (fresh_rt |> member "unattributed_entries" |> to_int))))
;;

let test_concurrent_metrics_keep_second_read_worker_free_and_reflect_appends env () =
  with_workspace (fun config ->
    Masc_test_deps.ensure_rng_initialized ();
    Kept.For_testing.reset_shared ();
    let base_path = config.Masc.Workspace.base_path in
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    let scope = Masc.Mcp_server.workspace_scope state in
    append config (row ~id:"cold-1" ~at:(Unix.gettimeofday () -. 15.0));
    let entered, signal_entered = Eio.Promise.create () in
    let release, signal_release = Eio.Promise.create () in
    let scans_1440 = Atomic.make 0 in
    let scans_30 = Atomic.make 0 in
    let blocked_once = Atomic.make false in
    with_read_pool env ~domain_count:2 (fun sw _read_pool ->
      Kept.For_testing.with_refresh_hook
        (fun ~base_path:path ~window_minutes ->
           if String.equal path base_path then (
             if window_minutes = 1440 then (
               Atomic.incr scans_1440;
               if Atomic.compare_and_set blocked_once false true then (
                 Eio.Promise.resolve signal_entered ();
                 Eio.Promise.await release))
             else if window_minutes = 30 then
               Atomic.incr scans_30))
        (fun () ->
           let rt_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Masc.Runtime_metrics_history.read_now ~base_path))
           in
           Eio.Promise.await entered;
           let mm_24h_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Stream.models_metrics_view ~base_path ~window_minutes:1440 ~bucket_minutes:60))
           in
           let rest_24h_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Stream.read_workspace_rest_snapshot_now ~scope
                   ~request:{ Stream.window_minutes = 1440; bucket_minutes = 60 }))
           in
           let mm_30m_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Stream.models_metrics_view ~base_path ~window_minutes:30 ~bucket_minutes:0))
           in
           Eio.Fiber.yield ();
           (match
              Eio.Time.with_timeout (Eio.Stdenv.clock env) 5.0 (fun () ->
                Ok
                  (Pool_lane.with_read (fun () ->
                     Domain_pool_ref.submit_cpu_or_inline ~name:"unrelated_read"
                       (fun () -> (Domain.self () :> int)))))
            with
            | Ok _ -> ()
            | Error `Timeout ->
              Eio.Promise.resolve signal_release ();
              Alcotest.fail "concurrent cold metrics scans saturated both read-pool workers");
           append config (row ~id:"cold-2" ~at:(Unix.gettimeofday ()));
           Eio.Promise.resolve signal_release ();
           let _rt = Eio.Promise.await_exn rt_p in
           let mm_24h =
             match Eio.Promise.await_exn mm_24h_p with
             | Ok agg -> agg
             | Error detail -> Alcotest.fail detail
           in
           let rest_24h =
             match Eio.Promise.await_exn rest_24h_p with
             | Ok snap -> snap
             | Error detail -> Alcotest.fail detail
           in
           let rest_total = ref (-1) in
           Stream.respond_workspace_rest_snapshot ~state ~now:Time_compat.now
             ~respond:(fun json ->
               rest_total := json |> member "total_entries" |> to_int;
               Masc.Http_reqd.Accepted_by_writer)
             rest_24h;
           let mm_30m =
             match Eio.Promise.await_exn mm_30m_p with
             | Ok agg -> agg
             | Error detail -> Alcotest.fail detail
           in
           Alcotest.(check int)
             "two trailing 24h readers share one trailing incremental refresh"
             2 (Atomic.get scans_1440);
           Alcotest.(check int) "30m window ran once after gate released" 1 (Atomic.get scans_30);
           Alcotest.(check int) "trailing models_metrics_view sees late append" 2
             mm_24h.Model_inference_metrics.total_entries;
           Alcotest.(check int) "trailing REST snapshot sees late append" 2 !rest_total;
           Alcotest.(check int) "30m window sees late append" 2
             mm_30m.Model_inference_metrics.total_entries)))
;;

let test_owner_cancellation_releases_metrics_flight_for_waiter env () =
  with_workspace (fun config ->
    Kept.For_testing.reset_shared ();
    let base_path = config.Masc.Workspace.base_path in
    append config (row ~id:"cancel-survive" ~at:(Unix.gettimeofday () -. 5.0));
    with_read_pool env ~domain_count:1 (fun sw read_pool ->
      let release_blocker = occupy_pool_worker sw read_pool in
      let owner_sw_ready, signal_owner_sw = Eio.Promise.create () in
      let owner_done =
        Eio.Fiber.fork_promise ~sw (fun () ->
          try
            Eio.Switch.run (fun owner_sw ->
              Eio.Promise.resolve signal_owner_sw owner_sw;
              ignore
                (Pool_lane.with_read (fun () ->
                   Masc.Runtime_metrics_history.read_now ~base_path)));
            `Completed
          with Exit -> `Cancelled)
      in
      let owner_sw = Eio.Promise.await owner_sw_ready in
      let waiter_p =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Pool_lane.with_read (fun () ->
            Stream.models_metrics_view ~base_path ~window_minutes:1440 ~bucket_minutes:60))
      in
      Eio.Fiber.yield ();
      Eio.Switch.fail owner_sw Exit;
      release_blocker ();
      let owner_status = Eio.Promise.await_exn owner_done in
      Alcotest.(check bool) "owner observed cancellation" true (owner_status = `Cancelled);
      match Eio.Promise.await_exn waiter_p with
      | Ok agg ->
        Alcotest.(check int) "waiter recovers cleanly after owner cancellation" 1
          agg.Model_inference_metrics.total_entries
      | Error detail -> Alcotest.fail detail))
;;

let test_worker_joining_trailing_flight_does_not_deadlock_single_worker_pool env () =
  let flights : (string, int) Single_flight.t = Single_flight.create () in
  let f1_started, signal_f1_started = Eio.Promise.create () in
  let f1_release, signal_f1_release = Eio.Promise.create () in
  let worker_entered, signal_worker_entered = Eio.Promise.create () in
  let runs = Atomic.make 0 in
  Eio.Switch.run (fun sw ->
    let bg_pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    let read_pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Domain_pool_ref.clear_for_tests ();
    Domain_pool_ref.set bg_pool;
    Domain_pool_ref.set_read read_pool;
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
      Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool bg_pool) (fun () ->
        Executor_pool_ref.For_testing.with_read_pool (Domain_pool.executor_pool read_pool) (fun () ->
          let submit body = Pool_work.submit (Pool_work.cpu ~name:"test_sf" body) in
          let compute () =
            let n = Atomic.fetch_and_add runs 1 + 1 in
            if n = 1 then (
              Eio.Promise.resolve signal_f1_started ();
              Eio.Promise.await f1_release);
            n
          in
          let f1_p =
            Eio.Fiber.fork_promise ~sw (fun () ->
              Pool_lane.with_read (fun () ->
                Single_flight.run flights ~key:"shared-24h" ~submit compute))
          in
          Eio.Promise.await f1_started;
          let trailing_owner_p =
            Eio.Fiber.fork_promise ~sw (fun () ->
              Single_flight.run flights ~key:"shared-24h" ~submit compute)
          in
          Eio.Fiber.yield ();
          let bg_worker_p =
            Eio.Fiber.fork_promise ~sw (fun () ->
              Pool_work.submit (Pool_work.cpu ~name:"bg_worker" (fun () ->
                Eio.Promise.resolve signal_worker_entered ();
                Single_flight.run flights ~key:"shared-24h" ~submit compute)))
          in
          Eio.Promise.await worker_entered;
          Eio.Time.sleep (Eio.Stdenv.clock env) 0.02;
          Eio.Promise.resolve signal_f1_release ();
          match
            Eio.Time.with_timeout (Eio.Stdenv.clock env) 5.0 (fun () ->
              let r1 = Eio.Promise.await_exn f1_p in
              let r2 = Eio.Promise.await_exn trailing_owner_p in
              let r3 = Eio.Promise.await_exn bg_worker_p in
              Ok (r1, r2, r3))
          with
          | Error `Timeout ->
            Alcotest.fail
              "worker joining Reading(current, Some next) deadlocked single-worker pool"
          | Ok (r1, r2, r3) ->
            Alcotest.(check int) "first flight result" 1 r1;
            Alcotest.(check int) "trailing owner shares stolen second flight" 2 r2;
            Alcotest.(check int) "worker stealer runs second flight inline" 2 r3;
            Alcotest.(check int) "exactly two flights ran" 2 (Atomic.get runs)))))
;;

let test_live_and_explicit_now_metrics_flights_are_isolated_and_cost_warmer_coalesces env () =
  with_workspace (fun config ->
    Kept.For_testing.reset_shared ();
    let base_path = config.Masc.Workspace.base_path in
    let live_now = Unix.gettimeofday () in
    append config (row ~id:"live-1" ~at:(live_now -. 10.0));
    (* Part 1: Queued explicit historical [refresh_shared ~now] stays isolated
       from live [refresh_shared_now] so historical timestamps never leak to
       live callers. *)
    let historical_now = 1_000.0 in
    with_read_pool env ~domain_count:1 (fun sw read_pool ->
      let release_blocker = occupy_pool_worker sw read_pool in
      let hist_p =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Pool_lane.with_read (fun () ->
            Kept.refresh_shared ~base_path ~window_minutes:60
              ~now:historical_now ()))
      in
      Eio.Fiber.yield ();
      let live_p =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Pool_lane.with_read (fun () ->
            Kept.refresh_shared_now ~base_path ~window_minutes:60 ()))
      in
      Eio.Fiber.yield ();
      release_blocker ();
      let hist_res = Eio.Promise.await_exn hist_p in
      let live_res = Eio.Promise.await_exn live_p in
      Alcotest.(check (float 0.001))
        "explicit refresh returns exact requested timestamp"
        historical_now hist_res.Kept.observed_at;
      Alcotest.(check bool)
        "live refresh never inherits historical timestamp"
        true (live_res.Kept.observed_at >= live_now -. 5.0));
    (* Part 2: Live [observe_cost_24h_usd_now] coalesces with queued
       [Runtime_metrics_history.read_now] into one 24h scan. *)
    Kept.For_testing.reset_shared ();
    let scans = Atomic.make 0 in
    with_read_pool env ~domain_count:1 (fun sw read_pool ->
      let release_blocker = occupy_pool_worker sw read_pool in
      Kept.For_testing.with_refresh_hook
        (fun ~base_path:path ~window_minutes ->
           if String.equal path base_path && window_minutes = 1440
           then Atomic.incr scans)
        (fun () ->
           let rt_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Masc.Runtime_metrics_history.read_now ~base_path))
           in
           let cost_p =
             Eio.Fiber.fork_promise ~sw (fun () ->
               Pool_lane.with_read (fun () ->
                 Stream.observe_cost_24h_usd_now ~base_path ()))
           in
           Eio.Fiber.yield ();
           release_blocker ();
           let rt_json = Eio.Promise.await_exn rt_p in
           let observed_at, obs = Eio.Promise.await_exn cost_p in
           Alcotest.(check int)
             "queued runtime_metrics and observe_cost_24h_usd_now share one scan"
             1 (Atomic.get scans);
           Alcotest.(check bool) "cost warmer observation succeeded" false obs.Stream.read_failed;
           Alcotest.(check bool) "cost warmer sampled live clock"
             true (observed_at >= live_now -. 5.0);
           Alcotest.(check int) "runtime history sees initial row" 1
             (rt_json |> member "unattributed_entries" |> to_int))))
;;

(* Jobs a pool worker took whose name ends with [suffix]. Work run in place is
   not counted. *)
let jobs_named suffix =
  let counted = Pool_wait.to_json () in
  List.concat_map
    (fun lane -> counted |> member lane |> member "by_name" |> to_list)
    [ "read"; "background" ]
  |> List.filter (fun job -> String.ends_with ~suffix (job |> member "name" |> to_string))
  |> List.fold_left (fun sum job -> sum + (job |> member "count" |> to_int)) 0
;;

(* With every row already read, an answer still goes over the whole day. It
   does so on a worker, and says what it says without a pool. *)
let test_runtime_history_is_answered_on_the_pool env () =
  with_workspace (fun config ->
    let module History = Masc.Runtime_metrics_history in
    Kept.For_testing.reset_shared ();
    let base_path = config.Masc.Workspace.base_path in
    let now = Unix.gettimeofday () in
    append config (row ~id:"answer-1" ~at:(now -. 20.0));
    append config (row ~id:"answer-2" ~at:(now -. 10.0));
    let unattributed = function
      | Model_inference_metrics.Runtime_history_ready ready ->
        ready.Model_inference_metrics.rh_unattributed_entries
      | Model_inference_metrics.Runtime_history_unavailable _ ->
        Alcotest.fail "the history did not read"
    in
    let in_place = Yojson.Safe.to_string (History.read ~base_path ~now) in
    with_read_pool env ~domain_count:1 (fun _sw _read ->
      Pool_lane.with_read (fun () ->
        let json_before = jobs_named "Runtime_metrics_history.answer_json" in
        let typed_before = jobs_named "Runtime_metrics_history.answer" in
        Alcotest.(check string) "the pool gives the same answer" in_place
          (Yojson.Safe.to_string (History.read ~base_path ~now));
        Alcotest.(check int) "the live answer has both rows" 2
          (History.read_now ~base_path |> member "unattributed_entries" |> to_int);
        Alcotest.(check int) "one job for each JSON answer" (json_before + 2)
          (jobs_named "Runtime_metrics_history.answer_json");
        Alcotest.(check int) "the typed answer has both rows" 2
          (unattributed (History.history ~base_path ~now));
        Alcotest.(check int) "the live typed answer has both rows" 2
          (unattributed (snd (History.history_now ~base_path)));
        Alcotest.(check int) "one job for each typed answer" (typed_before + 2)
          (jobs_named "Runtime_metrics_history.answer"))))
;;

let eio_test name f = Alcotest.test_case name `Quick (fun () -> Eio_main.run (fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env); Fun.protect ~finally:Fs_compat.clear_fs f))

let eio_env_test name f = Alcotest.test_case name `Quick (fun () -> Eio_main.run (fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env); Fun.protect ~finally:Fs_compat.clear_fs (f env)))

let () = Alcotest.run "Native model metrics query"
  ["reader", [eio_test "cold and committed snapshots" test_cold_and_subsequent_direct_reads;
    eio_test "cached snapshot reuses kept and caps windows" test_cached_snapshot_reuses_kept_and_caps_windows;
    eio_test "observe_cost_24h preserves cached cost on transient failure"
      test_observe_cost_24h_preserves_cached_cost_on_transient_failure;
    eio_test "query row expiry and empty buckets" test_row_deadline_and_empty_bucket;
    eio_test "actual cost diagnostic day expiry" test_cost_diagnostics_have_only_semantic_day_deadline;
    eio_test "empty file creates no clock deadline" test_empty_cost_file_does_not_make_a_clock_deadline;
    eio_test "subscribe/read debt and retirement" test_subscribe_read_and_retirement;
    eio_test "late REST admission after a first empty warmer read"
      (test_late_rest_admission_notifies_expiry ~warmer_had_deadline:false);
    eio_test "late REST admission after the warmer has settled the edge"
      (test_late_rest_admission_notifies_expiry ~warmer_had_deadline:true);
    eio_env_test "queued runtime and model metrics share one cold scan"
      test_queued_runtime_and_model_metrics_share_one_scan_and_stay_fresh;
    eio_env_test "concurrent cold metrics keep second read worker free and reflect appends"
      test_concurrent_metrics_keep_second_read_worker_free_and_reflect_appends;
    eio_env_test "owner cancellation releases metrics flight for waiter"
      test_owner_cancellation_releases_metrics_flight_for_waiter;
    eio_env_test "worker joining trailing flight does not deadlock single-worker pool"
      test_worker_joining_trailing_flight_does_not_deadlock_single_worker_pool;
    eio_env_test "live and explicit-now metrics flights are isolated and cost warmer coalesces"
      test_live_and_explicit_now_metrics_flights_are_isolated_and_cost_warmer_coalesces;
    eio_env_test "the runtime history is answered on the pool"
      test_runtime_history_is_answered_on_the_pool;
    Alcotest.test_case "typed query and invalidation" `Quick test_typed_query_and_invalidation]]
