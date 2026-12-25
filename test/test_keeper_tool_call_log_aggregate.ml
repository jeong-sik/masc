open Masc
open Test_keeper_tool_call_log_fixture

let aggregate ?n ?window_hours () =
  let sampling = Dashboard_http_tool_quality.select_sampling ?n ?window_hours () in
  match Dashboard_http_tool_quality.aggregate_summary sampling with
  | Ok summary -> summary
  | Error (Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail

(* The tool call store of a workspace whose base path is [base_path]. *)
let tool_calls_location base_path =
  Dated_jsonl.Store.at
    (Dated_jsonl.Store.root_of_masc_dir (Filename.concat base_path ".masc"))
    Tool_calls

let calls_of name rows =
  (List.find
     (fun (row : Dashboard_http_tool_quality.Summary.rate_row) -> String.equal row.name name)
     rows)
    .calls

let test_dashboard_aggregate_groups_runtime_fields () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k1" ~tool_name:"masc_status"
      ~input:(`Assoc []) ~output_text:"ok" ~result_bytes:2
      ~wire_outcome:Tool_result.Ok ~duration_ms:2.0
      ~model:"glm-5.1" ~lane:"tool_optional"
      ~tool_choice:"auto"
      ~thinking_enabled:false
      ~runtime_profile:"primary" ();
    let failure_output = "error: {\"ok\":false,\"error\":\"boom\"}" in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k2" ~tool_name:"masc_status"
      ~input:(`Assoc []) ~output_text:failure_output
      ~result_bytes:(String.length failure_output)
      ~wire_outcome:Tool_result.Error ~duration_ms:3.0
      ~model:"qwen3.5-27b-unified" ~lane:"retry"
      ~tool_choice:"auto"
      ~thinking_enabled:true
      ~runtime_profile:"local_qwen3_27b_only" ();
    let summary = aggregate ~n:10 () in
    Alcotest.(check int) "both calls are counted" 2 summary.total;
    Alcotest.(check int) "runtime bucket calls" 2 (calls_of "runtime" summary.by_model);
    Alcotest.(check int) "primary runtime bucket calls" 1
      (calls_of "primary" summary.by_runtime);
    Alcotest.(check int) "local runtime bucket calls" 1
      (calls_of "local_qwen3_27b_only" summary.by_runtime);
    Alcotest.(check int) "retry bucket calls" 1 (calls_of "retry" summary.by_lane);
    Alcotest.(check int) "enabled thinking calls" 1
      (calls_of "enabled" summary.by_thinking_mode);
    Alcotest.(check int) "auto tool_choice calls" 2
      (calls_of "auto" summary.by_tool_choice))

let test_dashboard_aggregate_missing_runtime_profile_is_unknown () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k-missing-runtime"
      ~tool_name:"masc_status"
      ~input:(`Assoc [])
      ~output_text:"ok"
      ~result_bytes:2
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:1.0
      ();
    let summary = aggregate ~n:10 () in
    Alcotest.(check int)
      "missing runtime profile goes to unknown bucket"
      1
      (calls_of Dashboard_http_tool_quality.unknown_runtime_profile_bucket
         summary.by_runtime))

let test_dashboard_aggregate_excludes_typed_deferred_from_failure_rate () =
  with_tmp_log (fun () ->
    let result =
      Tool_result.make_deferred
        ~tool_name:"keeper_wait"
        ~start_time:(Tool_timing.start ())
        ~data:(`Assoc [ "reason", `String "external_effect_pending" ])
        ()
    in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k-deferred"
      ~tool_name:"keeper_wait"
      ~input:(`Assoc [])
      ~output_text:(Tool_result.message result)
      ~result_bytes:(String.length (Tool_result.message result))
      ~wire_outcome:Tool_result.Unknown
      ~duration_ms:(Tool_result.duration_ms result)
      ~typed_result:result
      ();
    let summary = aggregate ~n:10 () in
    Alcotest.(check int)
      "deferred remains visible as typed neutral outcome"
      1
      summary.deferred;
    Alcotest.(check int)
      "deferred excluded from settled quality total"
      0
      summary.total;
    Alcotest.(check int)
      "deferred is not a failure"
      0
      summary.failure;
    Alcotest.(check bool)
      "deferred is absent from settled per-tool rates"
      true
      (List.is_empty summary.by_tool))

let test_dashboard_aggregate_separates_unsettled_from_malformed () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    let row fields =
      `Assoc
        ([ ("ts", `Float (Unix.gettimeofday ()))
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "pending")
         ; ("result_bytes", `Int 7)
         ; ("duration_ms", `Float 2.0)
         ]
         @ fields)
    in
    Dated_jsonl.append store (row [ "wire_outcome", `String "unknown" ]);
    Dated_jsonl.append store (row []);
    Dated_jsonl.append store (row [ "disposition", `String "future_state" ]);
    Dated_jsonl.append store
      (`Assoc
         [ "ts", `Float (Unix.gettimeofday ())
         ; "record_kind", `String "lifecycle_event"
         ; "keeper", `String "k"
         ; "tool", `String "vision_candidate"
         ; "wire_outcome", `String "unknown"
         ]);
    let summary = aggregate ~n:10 () in
    Alcotest.(check int) "known unknown wire outcomes stay readable" 2
      summary.unsettled;
    Alcotest.(check int) "unknown disposition token is malformed" 1
      summary.malformed;
    Alcotest.(check int) "unsettled rows stay out of settled total" 0
      summary.total)

(* A composition writes one [tool_call] row per step and one [composition_run]
   summary row for the whole run. The summary is not another call: counting it
   read one composition as its step count plus one calls, and its success as
   one more settled invocation (#38687). *)
let test_dashboard_aggregate_does_not_count_the_composition_summary () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    let row ~record_kind ~tool ~wire_outcome =
      `Assoc
        [ ("ts", `Float (Unix.gettimeofday ()))
        ; ("record_kind", `String record_kind)
        ; ("keeper", `String "k")
        ; ("tool", `String tool)
        ; ("input", `Assoc [])
        ; ("output", `String "ok")
        ; ("result_bytes", `Int 2)
        ; ("wire_outcome", `String wire_outcome)
        ; ("duration_ms", `Float 2.0)
        ]
    in
    Dated_jsonl.append store
      (row ~record_kind:"tool_call" ~tool:"step_one" ~wire_outcome:"ok");
    Dated_jsonl.append store
      (row ~record_kind:"tool_call" ~tool:"step_two" ~wire_outcome:"error");
    Dated_jsonl.append store
      (row ~record_kind:"composition_run" ~tool:"keeper_tool_composition"
         ~wire_outcome:"ok");
    let summary = aggregate ~n:10 () in
    Alcotest.(check int) "the two steps are the calls" 2
      summary.total;
    Alcotest.(check int) "only a step's success counts" 1
      summary.success;
    Alcotest.(check int) "the summary is not malformed" 0
      summary.malformed;
    let tools =
      summary.by_tool
      |> List.map (fun (row : Dashboard_http_tool_quality.Summary.tool_row) -> row.rate.name)
      |> List.sort String.compare
    in
    Alcotest.(check (list string)) "the summary row is not a tool's call"
      [ "step_one"; "step_two" ] tools)

let test_dashboard_aggregate_names_an_unknown_record_kind_malformed () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Float (Unix.gettimeofday ()))
         ; ("record_kind", `String "composition_runs")
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "ok")
         ; ("result_bytes", `Int 2)
         ; ("wire_outcome", `String "ok")
         ; ("duration_ms", `Float 2.0)
         ]);
    let summary = aggregate ~n:10 () in
    Alcotest.(check int) "a record kind nothing writes is malformed" 1
      summary.malformed;
    Alcotest.(check int) "and enters no total" 0
      summary.total)

let hour_row hour (summary : Dashboard_http_tool_quality.Summary.t) =
  List.find
    (fun (row : Dashboard_http_tool_quality.Summary.hour_row) -> String.equal row.hour hour)
    summary.hourly_trend

let test_dashboard_hourly_trend_numeric_ts () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    let ts = 1_710_000_000 in
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Int ts)
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "ok")
         ; ("result_bytes", `Int 2)
         ; ("wire_outcome", `String "ok")
         ; ("duration_ms", `Float 2.0)
         ]);
    let expected_hour =
      let tm = Unix.gmtime (Float.of_int ts) in
      Printf.sprintf "%04d-%02d-%02dT%02d"
        (tm.Unix.tm_year + 1900)
        (tm.Unix.tm_mon + 1)
        tm.Unix.tm_mday
        tm.Unix.tm_hour
    in
    let bucket = hour_row expected_hour (aggregate ~n:10 ()) in
    Alcotest.(check int) "hour bucket calls" 1 bucket.hour_calls;
    Alcotest.(check int) "hour bucket success" 1 bucket.hour_success)

(* The trend carries the bytes each hour's results returned: the sum of the
   rows' [result_bytes]. A row without [result_bytes] is malformed, dropped
   from every aggregate, so it adds no bytes to its hour. *)
let test_dashboard_hourly_trend_sums_result_bytes () =
  with_tmp_log_dir (fun dir ->
    let store = Dated_jsonl.open_store (tool_calls_location dir) in
    let hour_a = 1_710_000_000 in
    let hour_b = hour_a + 7_200 in
    let row ?result_bytes ts =
      `Assoc
        ([ ("ts", `Int ts)
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "ok")
         ; ("wire_outcome", `String "ok")
         ; ("duration_ms", `Float 2.0)
         ]
         @ (match result_bytes with
            | Some n -> [ ("result_bytes", `Int n) ]
            | None -> []))
    in
    List.iter
      (Dated_jsonl.append store)
      [ row ~result_bytes:2 hour_a
      ; row ~result_bytes:40 (hour_a + 60)
      ; row (hour_a + 120)
      ; row ~result_bytes:7 hour_b
      ];
    let summary = aggregate ~n:10 () in
    let hour_key ts =
      let tm = Unix.gmtime (Float.of_int ts) in
      Printf.sprintf "%04d-%02d-%02dT%02d"
        (tm.Unix.tm_year + 1900)
        (tm.Unix.tm_mon + 1)
        tm.Unix.tm_mday
        tm.Unix.tm_hour
    in
    let bucket ts = hour_row (hour_key ts) summary in
    Alcotest.(check int) "first hour sums its two results" 42
      (bucket hour_a).hour_result_bytes;
    Alcotest.(check int) "first hour counts only the two sized calls" 2
      (bucket hour_a).hour_calls;
    Alcotest.(check int) "second hour" 7
      (bucket hour_b).hour_result_bytes;
    Alcotest.(check int) "the row without result_bytes is malformed" 1
      summary.malformed)

let test_dashboard_aggregate_window_hours () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    let now = Unix.gettimeofday () in
    let inside = now -. (30.0 *. 60.0) in
    let outside = now -. (48.0 *. 3600.0) in
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Float inside)
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "ok")
         ; ("result_bytes", `Int 2)
         ; ("wire_outcome", `String "ok")
         ; ("duration_ms", `Float 2.0)
         ]);
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Float outside)
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "error: {\"ok\":false,\"error\":\"stale\"}")
         ; ("result_bytes", `Int 35)
         ; ("wire_outcome", `String "error")
         ; ("duration_ms", `Float 5.0)
         ]);
    List.iter (fun (window_hours, total) ->
      let summary = aggregate ~n:1 ~window_hours () in
      Alcotest.(check int) "window retains the matching rows without a recent cap" total
        summary.total;
      Alcotest.(check (option (float 0.0001))) "direct windows are not route-clamped"
        (Some window_hours)
        (match summary.sampling with
         | Dashboard_http_tool_quality.Window_hours hours -> Some hours
         | Dashboard_http_tool_quality.Recent_n _ -> None))
      [0.01, 0; 24., 1; 200., 2])

let test_dashboard_aggregate_drops_rows_without_result_bytes () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    let now = Unix.gettimeofday () in
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Float now)
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "ok")
         ; ("result_bytes", `Int 2)
         ; ("wire_outcome", `String "ok")
         ; ("duration_ms", `Float 2.0)
         ]);
    (* No [result_bytes]: an inline output string must not stand in for it. *)
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Float now)
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "error: {\"ok\":false,\"error\":\"boom\"}")
         ; ("wire_outcome", `String "error")
         ; ("duration_ms", `Float 5.0)
         ]);
    let summary = aggregate ~n:10 () in
    Alcotest.(check int) "malformed row counted" 1
      summary.malformed;
    Alcotest.(check int) "malformed row excluded from total" 1
      summary.total;
    Alcotest.(check int) "malformed row excluded from failures" 0
      summary.failure;
    Alcotest.(check int) "malformed row excluded from per-tool calls" 1
      (calls_of "masc_status"
         (List.map
            (fun (row : Dashboard_http_tool_quality.Summary.tool_row) -> row.rate)
            summary.by_tool));
    Alcotest.(check bool) "malformed row excluded from failure categories" true
      (List.is_empty summary.failure_categories))

let test_dashboard_aggregate_only_malformed_rows_is_empty_summary () =
  with_tmp_log_dir (fun dir ->
    let store =
      Dated_jsonl.open_store (tool_calls_location dir)
    in
    Dated_jsonl.append store
      (`Assoc
         [ ("ts", `Float (Unix.gettimeofday ()))
         ; ("keeper", `String "k")
         ; ("tool", `String "masc_status")
         ; ("input", `Assoc [])
         ; ("output", `String "ok")
         ; ("wire_outcome", `String "ok")
         ; ("duration_ms", `Float 2.0)
         ]);
    let summary = aggregate ~n:10 () in
    Alcotest.(check int) "malformed row counted" 1
      summary.malformed;
    Alcotest.(check int) "nothing aggregated" 0
      summary.total)

let test_dashboard_window_during_rotation ~again () =
  with_tmp_log (fun () ->
    let log tool =
      Keeper_tool_call_log.log_call
        ~keeper_name:"alice" ~tool_name:tool ~input:(`Assoc []) ~output_text:"ok"
        ~result_bytes:2 ~wire_outcome:Tool_result.Ok ~duration_ms:2.0 ()
    in
    log "masc_status";
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing day file" in
    let segment sequence =
      let day_prefix = Dated_jsonl.Layout.day_number_of_day_file_name (Filename.basename path) in
      Filename.concat (Filename.dirname path)
        (Dated_jsonl.Layout.rotated_segment_name ~day_prefix ~sequence)
    in
    let rotate n tool =
      Fs_compat.invalidate_cached_writer path;
      Unix.rename path (segment n);
      log tool
    in
    rotate 1 "masc_tasks";
    (* Open the first segment after selection and rotate the current file
       before it is inspected. Only a new enumeration can see segment 2. *)
    let opens = ref 0 in
    let before_open () =
      incr opens;
      if !opens = 1 then rotate 2 "masc_status"
      else if again && !opens = 2 then rotate 3 "masc_tasks"
    in
    let sampling = Dashboard_http_tool_quality.select_sampling ~window_hours:1.0 () in
    let result =
      Dated_jsonl.For_testing.with_before_file_open ~path:(segment 1) ~before_open (fun () ->
        Dashboard_http_tool_quality.aggregate_summary sampling)
    in
    Alcotest.(check int) "one new selection" 2 !opens;
    let total = function
      | Ok summary -> summary.Dashboard_http_tool_quality.Summary.total
      | Error (Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail
    in
    if again then begin
      (match result with
       | Error (Keeper_tool_call_log.Index_unavailable _) -> ()
       | Ok summary -> Alcotest.failf "published a partial window of %d rows" summary.total);
      Alcotest.(check int) "a later selection sees all four files" 4
        (total (Dashboard_http_tool_quality.aggregate_summary sampling))
    end else
      Alcotest.(check int) "all files contribute once" 3 (total result))

let test_dashboard_aggregate_caches_settled_and_invalidates_on_write_and_fault () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let log_ok () =
      Keeper_tool_call_log.log_call
        ~keeper_name:"alice" ~tool_name:"masc_status"
        ~input:(`Assoc []) ~output_text:"ok" ~result_bytes:2
        ~wire_outcome:Tool_result.Ok ~duration_ms:2.0 ()
    in
    log_ok ();
    log_ok ();
    Unix.sleepf 0.08;
    let summary_ok sampling =
      match Dashboard_http_tool_quality.aggregate_summary sampling with
      | Ok summary -> summary
      | Error (Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail
    in
    let win = Dashboard_http_tool_quality.select_sampling ~window_hours:1.0 () in
    let rec_n = Dashboard_http_tool_quality.select_sampling ~n:10 () in
    let w1 = summary_ok win in
    let w2 = summary_ok win in
    Alcotest.(check int) "window warm total" 2 w1.Dashboard_http_tool_quality.Summary.total;
    Alcotest.(check int) "window warm hit total" 2 w2.Dashboard_http_tool_quality.Summary.total;
    let r1 = summary_ok rec_n in
    let r2 = summary_ok rec_n in
    Alcotest.(check int) "recent warm total" 2 r1.Dashboard_http_tool_quality.Summary.total;
    Alcotest.(check int) "recent warm hit total" 2 r2.Dashboard_http_tool_quality.Summary.total;
    log_ok ();
    Alcotest.(check int) "window sees log_call immediately" 3
      (summary_ok win).Dashboard_http_tool_quality.Summary.total;
    Alcotest.(check int) "recent sees log_call immediately" 3
      (summary_ok rec_n).Dashboard_http_tool_quality.Summary.total;
    let day_path =
      match Dated_jsonl.range_day_file_paths_result store
              ~since:"1970-01-01" ~until:"9999-12-31" with
      | Ok (path :: _) -> path
      | Ok [] -> Alcotest.fail "expected tool call day file"
      | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
    in
    let month_path = Filename.dirname day_path in
    let saved_month = month_path ^ ".saved" in
    Unix.rename month_path saved_month;
    Out_channel.with_open_bin month_path (fun _ -> ());
    Fun.protect
      ~finally:(fun () ->
        Sys.remove month_path;
        Unix.rename saved_month month_path)
      (fun () ->
        match Dashboard_http_tool_quality.aggregate_summary win with
        | Error (Keeper_tool_call_log.Index_unavailable _) -> ()
        | Ok _ -> Alcotest.fail "unreadable month dir must not return cached window summary");
    Alcotest.(check int) "window recovers after restore" 3
      (summary_ok win).Dashboard_http_tool_quality.Summary.total;
    (* Warm recent_summary_cache on the settled store, then tamper with a
       continuity file in-place: recent_n must fail closed instead of serving
       the cached summary. *)
    Unix.sleepf 0.08;
    Alcotest.(check int) "recent settled warm" 3
      (summary_ok rec_n).Dashboard_http_tool_quality.Summary.total;
    Alcotest.(check int) "recent settled hit" 3
      (summary_ok rec_n).Dashboard_http_tool_quality.Summary.total;
    let continuity_dir = Filename.concat (Dated_jsonl.base_dir store) ".continuity" in
    let continuity_file =
      match
        Sys.readdir continuity_dir
        |> Array.to_list
        |> List.filter (fun name -> Filename.check_suffix name ".json")
      with
      | name :: _ -> Filename.concat continuity_dir name
      | [] -> Alcotest.fail "expected continuity .json record after recent_n read"
    in
    let saved_continuity = Fs_compat.load_file continuity_file in
    Out_channel.with_open_bin continuity_file (fun oc -> output_string oc "{corrupt");
    Fun.protect
      ~finally:(fun () ->
        Out_channel.with_open_bin continuity_file (fun oc -> output_string oc saved_continuity))
      (fun () ->
        match Dashboard_http_tool_quality.aggregate_summary rec_n with
        | Error (Keeper_tool_call_log.Index_unavailable _) -> ()
        | Ok _ -> Alcotest.fail "tampered continuity record must not return cached recent_n summary");
    Alcotest.(check int) "recent recovers after continuity restore" 3
      (summary_ok rec_n).Dashboard_http_tool_quality.Summary.total)
;;

let suites =
  [ ( "dashboard aggregate"
    , [ eio_test "dashboard aggregate groups runtime fields"
            test_dashboard_aggregate_groups_runtime_fields
      ; eio_test "dashboard aggregate marks missing runtime profile unknown"
            test_dashboard_aggregate_missing_runtime_profile_is_unknown
      ; eio_test "dashboard aggregate keeps deferred neutral"
            test_dashboard_aggregate_excludes_typed_deferred_from_failure_rate
      ; eio_test "dashboard aggregate separates unsettled and malformed"
            test_dashboard_aggregate_separates_unsettled_from_malformed
      ; eio_test "dashboard aggregate does not count the composition summary"
            test_dashboard_aggregate_does_not_count_the_composition_summary
      ; eio_test "dashboard aggregate names an unknown record kind malformed"
            test_dashboard_aggregate_names_an_unknown_record_kind_malformed
      ; eio_test "dashboard hourly trend buckets numeric ts"
            test_dashboard_hourly_trend_numeric_ts
      ; eio_test "dashboard hourly trend sums result bytes"
            test_dashboard_hourly_trend_sums_result_bytes
      ; eio_test "dashboard aggregate window hours"
            test_dashboard_aggregate_window_hours
      ; eio_test "dashboard aggregate drops rows without result_bytes"
            test_dashboard_aggregate_drops_rows_without_result_bytes
      ; eio_test "dashboard aggregate with only malformed rows is empty"
            test_dashboard_aggregate_only_malformed_rows_is_empty_summary
      ; eio_test "tool quality window includes both sides of a rotation"
            (test_dashboard_window_during_rotation ~again:false)
      ; eio_test "discard a tool quality window that rotates again on retry"
            (test_dashboard_window_during_rotation ~again:true)
      ; eio_test "tool quality aggregate caches settled reads and invalidates on write/fault"
            test_dashboard_aggregate_caches_settled_and_invalidates_on_write_and_fault
      ] )
  ]
