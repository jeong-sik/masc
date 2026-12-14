(** TUI GraphQL [Query.toolSeries] contract test.

    Runs the queries generated from
    [lib/masc_tui/protocol/tool_series_graphql/tool_series_graphql.atd] and
    [lib/masc_tui/protocol/tool_series_summary_graphql/tool_series_summary_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answers through [Masc_tui_protocol.Wire_runtime.decode_tool_series_chart]
    and [Masc_tui_protocol.Wire_runtime.decode_tool_series_summary_graphql]. A
    field an ATD selects that the schema does not have fails the live case. The
    width, span, and optional tool filter reach the server's reader as the TUI
    wrote them, and the bucket and summary rules the TUI relies on hold on both
    paths. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Series = Tool_metrics_series
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Series_query = Masc_tui_protocol.Tool_series_graphql_query
module Summary_query = Masc_tui_protocol.Tool_series_summary_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_tool_series_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let hour = 3600.0
let until = 1_790_002_800.0
let since = until -. (3.0 *. hour)

let ok = function
  | Ok v -> v
  | Error e -> Alcotest.failf "series setup: %s" e

(* Three hourly buckets: three calls with the durations 100, 200 and 300 ms and
   one failure; one deferred call of 50 ms; nothing. *)
let series =
  let builder =
    Series.builder
      (ok (Series.window ~since ~until ~width:Series.Hour ~utc_offset_min:0))
  in
  let sample ts disposition duration_ms : Series.sample =
    { ts
    ; tool_name = "tool_execute"
    ; disposition
    ; duration_ms
    ; result_bytes = None
    ; failure_class = None
    ; caller = None
    }
  in
  List.iter
    (fun s -> ok (Series.add builder s))
    [ sample (since +. 10.0) Series.Completed 100.0
    ; sample (since +. 20.0) Series.Failed 300.0
    ; sample (since +. 30.0) Series.Completed 200.0
    ; sample (since +. hour +. 5.0) Series.Deferred 50.0
    ];
  Series.finish builder

let summary_series =
  let builder =
    Series.builder
      (ok (Series.window ~since ~until ~width:Series.Hour ~utc_offset_min:0))
  in
  let add_samples ~base_ts ~start_idx specs =
    let idx = ref start_idx in
    List.iter
      (fun (count, disposition, failure_class) ->
        for _ = 1 to count do
          incr idx;
          let sample : Series.sample =
            { ts = base_ts +. Float.of_int !idx
            ; tool_name = "tool_execute"
            ; disposition
            ; duration_ms = 10.0 *. Float.of_int !idx
            ; result_bytes = None
            ; failure_class
            ; caller = None
            }
          in
          ok (Series.add builder sample)
        done)
      specs
  in
  add_samples ~base_ts:since ~start_idx:0
    [ (1, Series.Completed, None)
    ; (1, Series.Failed, Some Tool_result.Dependency_unavailable)
    ; (2, Series.Failed, Some Tool_result.Policy_rejection)
    ; (3, Series.Failed, Some Tool_result.Runtime_failure)
    ; (4, Series.Failed, Some Tool_result.Workflow_rejection)
    ; (5, Series.Failed, Some Tool_result.Operator_cancelled)
    ; (6, Series.Failed, None)
    ];
  add_samples ~base_ts:(since +. hour) ~start_idx:22
    [ (3, Series.Deferred, None) ];
  Series.finish builder

(* Runs the generated query against the live server and returns the raw answer
   and what the reader was asked. *)
let ask ~bucket ~since_hours =
  with_workspace @@ fun ~config ->
  let saw = ref [] in
  let reader ~since_hours ~width ?utc_offset_min ?tool_name () =
    saw := ((since_hours, width), (utc_offset_min, tool_name)) :: !saw;
    Ok series
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~tool_series:reader ~allow_mutations:false
      ~variables_json:
        (`Assoc [ ("bucket", `String bucket); ("sinceHours", `Int since_hours) ])
      ~query:Series_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  (Yojson.Safe.from_string resp.body, List.rev !saw)

let ask_path ~fixture path =
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let variables_json =
    match Uri.get_query_param uri "variables" with
    | Some raw -> Yojson.Safe.from_string raw
    | None -> Alcotest.failf "missing variables param in %s" path
  in
  with_workspace @@ fun ~config ->
  let saw = ref [] in
  let reader ~since_hours ~width ?utc_offset_min ?tool_name () =
    saw := ((since_hours, width), (utc_offset_min, tool_name)) :: !saw;
    Ok fixture
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~tool_series:reader ~allow_mutations:false ~variables_json ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  (Yojson.Safe.from_string resp.body, List.rev !saw)

let width_pp fmt = function
  | Series.Hour -> Format.pp_print_string fmt "Hour"
  | Series.Day -> Format.pp_print_string fmt "Day"

let saw_t =
  Alcotest.(
    list
      (pair
         (pair (float 0.0) (testable width_pp ( = )))
         (pair (option int) (option string))))

let decode_ok ~bucket_width label json =
  match Wire_runtime.decode_tool_series_chart ~bucket_width json with
  | Ok s -> s
  | Error msg ->
      Alcotest.failf "%s: decode_tool_series_chart failed: %s" label msg

let decode_summary_ok ~bucket_width ?tool_filter label json =
  match
    Wire_runtime.decode_tool_series_summary_graphql ~bucket_width ?tool_filter
      json
  with
  | Ok s -> s
  | Error msg ->
      Alcotest.failf "%s: decode_tool_series_summary_graphql failed: %s" label
        msg

let test_query_fits_get_budget () =
  let path = Wire_runtime.tool_series_path ~bucket:`Hour ~since_hours:24 in
  Alcotest.(check bool) "tool_series_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "tool_series_path well under the 7500-char GET limit"
    true
    (String.length path < 7500);
  Alcotest.(check string) "operation_name" "TuiToolSeriesQuery"
    Series_query.operation_name;
  Alcotest.(check bool) "an hour and a day are different paths" true
    (path <> Wire_runtime.tool_series_path ~bucket:`Day ~since_hours:24);
  Alcotest.(check string) "a span under one hour is read as one"
    (Wire_runtime.tool_series_path ~bucket:`Hour ~since_hours:1)
    (Wire_runtime.tool_series_path ~bucket:`Hour ~since_hours:0);
  let filtered_all =
    Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:24 ()
  in
  let filtered_tool =
    Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:24
      ~tool:"tool_execute" ()
  in
  Alcotest.(check bool) "tool_series_filtered_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" filtered_all
     && String.starts_with ~prefix:"/graphql?query=" filtered_tool);
  Alcotest.(check bool)
    "tool_series_filtered_path well under the 7500-char GET limit" true
    (String.length filtered_all < 7500 && String.length filtered_tool < 7500);
  Alcotest.(check string) "summary operation_name" "TuiToolSeriesSummaryQuery"
    Summary_query.operation_name;
  Alcotest.(check bool) "chart and summary paths differ even without a tool" true
    (path <> filtered_all);
  Alcotest.(check bool) "filtered and unfiltered summary paths differ" true
    (filtered_all <> filtered_tool);
  Alcotest.(check string) "tool filter whitespace is trimmed" filtered_tool
    (Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:24
       ~tool:"  tool_execute  " ());
  Alcotest.(check string) "blank tool filter omits toolName" filtered_all
    (Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:24
       ~tool:"   " ());
  Alcotest.(check string) "summary span under one hour is read as one"
    (Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:1 ())
    (Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:0 ())

let test_live_roundtrip_via_atdgen () =
  let json, saw = ask ~bucket:"HOUR" ~since_hours:24 in
  Alcotest.check saw_t "the reader is asked for what the TUI wrote"
    [ ((24.0, Series.Hour), (None, None)) ] saw;
  let s = decode_ok ~bucket_width:`Hour "hour" json in
  Alcotest.(check (float 0.0)) "generated_at is the end of the window" until
    s.generated_at_unix;
  Alcotest.(check int) "the offset is 0" 0 s.utc_offset_min;
  Alcotest.(check bool) "the width is the one asked for" true
    (s.bucket_width = `Hour);
  Alcotest.(check (list (float 0.0))) "one bucket per hour, oldest first"
    [ since; since +. hour; since +. (2.0 *. hour) ]
    (List.map (fun (b : Wire_runtime.tool_series_bucket) -> b.start_unix) s.buckets);
  (match List.map (fun (b : Wire_runtime.tool_series_bucket) -> b.activity) s.buckets with
   | [ Wire_runtime.Series_active a; Wire_runtime.Series_active d; Wire_runtime.Series_idle ]
     ->
       Alcotest.(check (list int)) "the first bucket's counts" [ 3; 1; 0 ]
         [ a.calls; a.failures; a.deferred ];
       Alcotest.(check (float 0.0)) "its p95 is the slowest of three" 300.0 a.p95_ms;
       Alcotest.(check (list int)) "the second bucket's counts" [ 1; 0; 1 ]
         [ d.calls; d.failures; d.deferred ];
       Alcotest.(check (float 0.0)) "its p95" 50.0 d.p95_ms
   | _ -> Alcotest.fail "expected active, active and idle buckets");
  let json, saw = ask ~bucket:"DAY" ~since_hours:168 in
  Alcotest.check saw_t "a day and a week reach the reader"
    [ ((168.0, Series.Day), (None, None)) ] saw;
  let s = decode_ok ~bucket_width:`Day "day" json in
  Alcotest.(check bool) "the width is the one asked for, a day" true
    (s.bucket_width = `Day)

let test_filtered_tool_series_args_and_totals () =
  with_workspace @@ fun ~config ->
  let open Yojson.Safe.Util in
  let saw = ref [] in
  let reader ~since_hours ~width ?utc_offset_min ?tool_name () =
    saw := ((since_hours, width), (utc_offset_min, tool_name)) :: !saw;
    Ok series
  in
  let query =
    "query Filtered($b: ToolSeriesWidth!, $h: Int, $o: Int, $t: String) { \
     toolSeries(bucket: $b, sinceHours: $h, utcOffsetMin: $o, toolName: $t) { \
     generatedAt windowSince total { callCount failureCount \
     failureUnclassifiedCount deferredCount totalMs p50Ms p95Ms maxMs \
     failureClasses { dependencyUnavailable policyRejection runtimeFailure \
     workflowRejection operatorCancelled } } topByTime { name usage { \
     callCount totalMs } } buckets { start callCount failureUnclassifiedCount \
     totalMs p50Ms maxMs } } }"
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~tool_series:reader ~allow_mutations:false
      ~variables_json:
        (`Assoc
          [ ("b", `String "HOUR")
          ; ("h", `Int 24)
          ; ("o", `Int 540)
          ; ("t", `String "Execute")
          ])
      ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Alcotest.check saw_t "utcOffsetMin and toolName reach the reader"
    [ ((24.0, Series.Hour), (Some 540, Some "Execute")) ] (List.rev !saw);
  let json = Yojson.Safe.from_string resp.body in
  Alcotest.(check int) "no GraphQL errors" 0
    (match json |> member "errors" with `Null -> 0 | e -> List.length (to_list e));
  let data = json |> member "data" |> member "toolSeries" in
  Alcotest.(check (float 0.0)) "windowSince" since
    (data |> member "windowSince" |> to_float);
  let total = data |> member "total" in
  Alcotest.(check int) "total callCount" 4 (total |> member "callCount" |> to_int);
  Alcotest.(check int) "total failureCount" 1
    (total |> member "failureCount" |> to_int);
  Alcotest.(check int) "total failureUnclassifiedCount" 1
    (total |> member "failureUnclassifiedCount" |> to_int);
  Alcotest.(check int) "total deferredCount" 1
    (total |> member "deferredCount" |> to_int);
  Alcotest.(check (float 0.0)) "total totalMs" 650.0
    (total |> member "totalMs" |> to_float);
  let top = data |> member "topByTime" |> to_list in
  Alcotest.(check (list string)) "topByTime names" [ "tool_execute" ]
    (List.map (fun row -> row |> member "name" |> to_string) top)

let answer ~buckets =
  Yojson.Safe.from_string
    (Printf.sprintf {|{"data":{"toolSeries":{"generatedAt":1790002800.0,"buckets":[%s]}}}|}
       buckets)

let bucket ~calls ~failures ~deferred ~p95 =
  Printf.sprintf
    {|{"start":1789992000.0,"callCount":%d,"failureCount":%d,"deferredCount":%d,"p95Ms":%s}|}
    calls failures deferred p95

let test_unreadable_answers_are_errors () =
  let is_error label json =
    match Wire_runtime.decode_tool_series_chart ~bucket_width:`Hour json with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  (match
     Wire_runtime.decode_tool_series_chart ~bucket_width:`Hour
       (answer ~buckets:(bucket ~calls:2 ~failures:1 ~deferred:0 ~p95:"12.5"))
   with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "the baseline answer must decode: %s" msg);
  is_error "GraphQL errors"
    (Yojson.Safe.from_string
       {|{"errors":[{"message":"Tool series reader is not configured"}],"data":null}|});
  is_error "no toolSeries" (Yojson.Safe.from_string {|{"data":{}}|});
  is_error "no buckets" (answer ~buckets:"");
  is_error "a call without a p95"
    (answer ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:"null"));
  is_error "a p95 in a bucket with no calls"
    (answer ~buckets:(bucket ~calls:0 ~failures:0 ~deferred:0 ~p95:"3.5"));
  is_error "a failure in a bucket with no calls"
    (answer ~buckets:(bucket ~calls:0 ~failures:1 ~deferred:0 ~p95:"null"));
  is_error "more failed and deferred calls than calls"
    (answer ~buckets:(bucket ~calls:2 ~failures:2 ~deferred:1 ~p95:"1.0"));
  is_error "a negative failure count under a positive call count"
    (answer ~buckets:(bucket ~calls:2 ~failures:(-1) ~deferred:0 ~p95:"1.0"));
  is_error "a quoted call count"
    (answer
       ~buckets:
         {|{"start":1.0,"callCount":"2","failureCount":0,"deferredCount":0,"p95Ms":1.0}|});
  is_error "a quoted deferred count"
    (answer
       ~buckets:
         {|{"start":1.0,"callCount":2,"failureCount":0,"deferredCount":"1","p95Ms":1.0}|});
  is_error "a quoted p95"
    (answer ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:{|"12.5"|}));
  is_error "a quoted NaN p95"
    (answer ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:{|"NaN"|}));
  is_error "a quoted start"
    (answer
       ~buckets:
         {|{"start":"1.0","callCount":2,"failureCount":0,"deferredCount":0,"p95Ms":1.0}|});
  is_error "a quoted generatedAt"
    (Yojson.Safe.from_string
       (Printf.sprintf
          {|{"data":{"toolSeries":{"generatedAt":"1790002800.0","buckets":[%s]}}}|}
          (bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:"1.0")));
  is_error "a count missing"
    (answer
       ~buckets:{|{"start":1.0,"callCount":2,"failureCount":0,"p95Ms":1.0}|})

let test_summary_live_roundtrip_via_atdgen () =
  let unfiltered_path =
    Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:24 ()
  in
  let json, saw = ask_path ~fixture:summary_series unfiltered_path in
  Alcotest.check saw_t "unfiltered summary omits toolName"
    [ ((24.0, Series.Hour), (None, None)) ] saw;
  let summary = decode_summary_ok ~bucket_width:`Hour "unfiltered" json in
  Alcotest.(check (option string)) "no tool filter" None summary.tool_filter;
  Alcotest.(check int) "total_calls" 25 summary.total_calls;
  Alcotest.(check int) "total_failures" 21 summary.total_failures;
  Alcotest.(check int) "total_deferred" 3 summary.total_deferred;
  Alcotest.(check (option (float 0.0))) "total p50_ms" (Some 130.0)
    summary.p50_ms;
  Alcotest.(check (option (float 0.0))) "total p95_ms" (Some 240.0)
    summary.p95_ms;
  let fc = summary.failure_classes in
  Alcotest.(check (list int)) "all six failure class counters"
    [ 1; 2; 3; 4; 5; 6 ]
    [ fc.dependency_unavailable
    ; fc.policy_rejection
    ; fc.runtime_failure
    ; fc.workflow_rejection
    ; fc.operator_cancelled
    ; fc.unclassified
    ];
  Alcotest.(check (float 0.0)) "series generated_at" until
    summary.series.generated_at_unix;
  Alcotest.(check int) "series offset is 0" 0 summary.series.utc_offset_min;
  Alcotest.(check bool) "series bucket_width is Hour" true
    (summary.series.bucket_width = `Hour);
  (match
     List.map
       (fun (b : Wire_runtime.tool_series_bucket) -> b.activity)
       summary.series.buckets
   with
   | [ Wire_runtime.Series_active a; Wire_runtime.Series_active d; Wire_runtime.Series_idle ]
     ->
       Alcotest.(check (list int)) "first bucket counts" [ 22; 21; 0 ]
         [ a.calls; a.failures; a.deferred ];
       Alcotest.(check (float 0.0)) "first bucket p95" 210.0 a.p95_ms;
       Alcotest.(check (list int)) "second bucket counts" [ 3; 0; 3 ]
         [ d.calls; d.failures; d.deferred ];
       Alcotest.(check (float 0.0)) "second bucket p95" 250.0 d.p95_ms
   | _ -> Alcotest.fail "expected active, active and idle buckets");
  let filtered_path =
    Wire_runtime.tool_series_filtered_path ~bucket:`Day ~since_hours:168
      ~tool:"  tool_execute  " ()
  in
  let json, saw = ask_path ~fixture:summary_series filtered_path in
  Alcotest.check saw_t "filtered summary forwards trimmed toolName and Day"
    [ ((168.0, Series.Day), (None, Some "tool_execute")) ] saw;
  let filtered =
    decode_summary_ok ~bucket_width:`Day ~tool_filter:"  tool_execute  "
      "filtered" json
  in
  Alcotest.(check (option string)) "trimmed tool_filter" (Some "tool_execute")
    filtered.tool_filter;
  Alcotest.(check bool) "series bucket_width is Day" true
    (filtered.series.bucket_width = `Day);
  let blank =
    decode_summary_ok ~bucket_width:`Day ~tool_filter:"   " "blank filter" json
  in
  Alcotest.(check (option string)) "blank tool_filter normalizes to None" None
    blank.tool_filter

let summary_answer ?(total =
    {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|})
    ~buckets () =
  Yojson.Safe.from_string
    (Printf.sprintf
       {|{"data":{"toolSeries":{"generatedAt":1790002800.0,"total":%s,"buckets":[%s]}}}|}
       total buckets)

let test_unreadable_summary_answers_are_errors () =
  let base_bucket = bucket ~calls:2 ~failures:1 ~deferred:0 ~p95:"12.5" in
  let is_error label json =
    match
      Wire_runtime.decode_tool_series_summary_graphql ~bucket_width:`Hour json
    with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  (match
     Wire_runtime.decode_tool_series_summary_graphql ~bucket_width:`Hour
       (summary_answer ~buckets:base_bucket ())
   with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "the baseline summary answer must decode: %s" msg);
  is_error "GraphQL errors"
    (Yojson.Safe.from_string
       {|{"errors":[{"message":"Tool series reader is not configured"}],"data":null}|});
  is_error "missing total" (answer ~buckets:base_bucket);
  is_error "empty buckets" (summary_answer ~buckets:"" ());
  is_error "missing failureClasses"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "missing p50Ms key"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "quoted total callCount"
    (summary_answer
       ~total:
         {|{"callCount":"2","failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "quoted failureClasses count"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":"1","workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "negative failureUnclassifiedCount"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":-1,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "quoted p50Ms"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":"10.0","p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "quoted NaN p50Ms"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":"NaN","p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "negative p50Ms"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":-1.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "negative p95Ms"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":-0.5}|}
       ~buckets:base_bucket ());
  is_error "total failures + deferred exceeds callCount"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":2,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":2,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":1,"p50Ms":10.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "total failure breakdown exceeds failureCount"
    (summary_answer
       ~total:
         {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":1,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|}
       ~buckets:base_bucket ());
  is_error "invalid bucket inside summary"
    (summary_answer
       ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:"null") ())

let () =
  Alcotest.run "TUI GraphQL tool series"
    [ ( "contract"
      , [ Alcotest.test_case "the query fits the GET budget" `Quick
            test_query_fits_get_budget
        ; Alcotest.test_case "the server's answer decodes through atdgen" `Quick
            test_live_roundtrip_via_atdgen
        ; Alcotest.test_case
            "filtered summary path and answer decode through atdgen" `Quick
            test_summary_live_roundtrip_via_atdgen
        ; Alcotest.test_case "filtered args, windowSince, total and topByTime resolve"
            `Quick test_filtered_tool_series_args_and_totals
        ; Alcotest.test_case "an unreadable answer is an error" `Quick
            test_unreadable_answers_are_errors
        ; Alcotest.test_case "an unreadable summary answer is an error" `Quick
            test_unreadable_summary_answers_are_errors
        ] )
    ]
