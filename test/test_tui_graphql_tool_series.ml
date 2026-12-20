(** Run the generated toolSeries GET through the server schema. Check
    the same calls through the stream encoder and verify that the chart,
    window totals and all failure classes agree. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Series = Tool_metrics_series
module Wire = Masc_tui_protocol.Wire_tool_series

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

let decode_summary_ok ~bucket_width ?tool_filter label json =
  match
    Wire.decode_graphql ~bucket_width ?tool_filter
      json
  with
  | Ok s -> s
  | Error msg ->
      Alcotest.failf "%s: decode_tool_series_summary_graphql failed: %s" label
        msg

let test_query_fits_get_budget () =
  let filtered_all =
    Wire.path ~bucket:`Hour ~since_hours:24 ()
  in
  let filtered_tool =
    Wire.path ~bucket:`Hour ~since_hours:24
      ~tool:"tool_execute" ()
  in
  Alcotest.(check bool) "tool series path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" filtered_all
     && String.starts_with ~prefix:"/graphql?query=" filtered_tool);
  Alcotest.(check bool)
    "tool series path under the 7500-char GET limit" true
    (String.length filtered_all < 7500 && String.length filtered_tool < 7500);
  Alcotest.(check bool) "filtered and unfiltered summary paths differ" true
    (filtered_all <> filtered_tool);
  Alcotest.(check string) "tool filter whitespace is trimmed" filtered_tool
    (Wire.path ~bucket:`Hour ~since_hours:24
       ~tool:"  tool_execute  " ());
  Alcotest.(check string) "blank tool filter omits toolName" filtered_all
    (Wire.path ~bucket:`Hour ~since_hours:24
       ~tool:"   " ());
  Alcotest.(check string) "summary span under one hour is read as one"
    (Wire.path ~bucket:`Hour ~since_hours:1 ())
    (Wire.path ~bucket:`Hour ~since_hours:0 ())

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
     generatedAt windowSince total { ...Usage } \
     topByTime { name usage { ...Usage } } \
     buckets { start callCount failureUnclassifiedCount totalMs p50Ms maxMs } } } \
     fragment Usage on ToolSeriesStat { callCount failureCount \
     failureUnclassifiedCount deferredCount totalMs p50Ms p95Ms maxMs \
     failureClasses { dependencyUnavailable policyRejection runtimeFailure \
     workflowRejection operatorCancelled } }"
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
    (List.map (fun row -> row |> member "name" |> to_string) top);
  (match top with
   | [ row ] ->
       Alcotest.(check bool) "single tool's usage accounts for the whole window"
         true (Yojson.Safe.equal total (row |> member "usage"))
   | _ -> Alcotest.fail "expected just the filtered tool");
  let buckets = data |> member "buckets" |> to_list in
  List.iter2
    (fun (expected : Series.bucket) actual ->
      let s = expected.summary in
      Alcotest.(check (float 0.0)) "bucket start" expected.start
        (actual |> member "start" |> to_float);
      Alcotest.(check int) "bucket callCount" s.call_count
        (actual |> member "callCount" |> to_int);
      Alcotest.(check int) "bucket unclassified" s.failure_unclassified_count
        (actual |> member "failureUnclassifiedCount" |> to_int);
      Alcotest.(check (float 0.0)) "bucket totalMs" s.total_ms
        (actual |> member "totalMs" |> to_float);
      List.iter
        (fun (field, value) ->
          Alcotest.(check (option (float 0.0))) field value
            (actual |> member field |> to_float_option))
        [ "p50Ms", s.p50_ms; "maxMs", s.max_ms ])
    series.buckets buckets

let answer ~buckets =
  Yojson.Safe.from_string
    (Printf.sprintf {|{"data":{"toolSeries":{"generatedAt":1790002800.0,"buckets":[%s]}}}|}
       buckets)

let bucket ~calls ~failures ~deferred ~p95 =
  Printf.sprintf
    {|{"start":1789992000.0,"callCount":%d,"failureCount":%d,"deferredCount":%d,"p95Ms":%s}|}
    calls failures deferred p95

let summary_answer ?(total =
    {|{"callCount":2,"failureCount":1,"failureClasses":{"dependencyUnavailable":0,"policyRejection":0,"runtimeFailure":1,"workflowRejection":0,"operatorCancelled":0},"failureUnclassifiedCount":0,"deferredCount":0,"p50Ms":10.0,"p95Ms":12.5}|})
    ~buckets () =
  Yojson.Safe.from_string
    (Printf.sprintf
       {|{"data":{"toolSeries":{"generatedAt":1790002800.0,"total":%s,"buckets":[%s]}}}|}
       total buckets)

let test_unreadable_answers_are_errors () =
  let answer_with_total ~buckets = summary_answer ~buckets () in
  let is_error label json =
    match Wire.decode_graphql ~bucket_width:`Hour json with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  (match
     Wire.decode_graphql ~bucket_width:`Hour
       (answer_with_total ~buckets:(bucket ~calls:2 ~failures:1 ~deferred:0 ~p95:"12.5"))
   with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "the baseline answer must decode: %s" msg);
  is_error "GraphQL errors"
    (Yojson.Safe.from_string
       {|{"errors":[{"message":"Tool series reader is not configured"}],"data":null}|});
  is_error "no toolSeries" (Yojson.Safe.from_string {|{"data":{}}|});
  is_error "no buckets" (answer_with_total ~buckets:"");
  is_error "a call without a p95"
    (answer_with_total ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:"null"));
  is_error "a p95 in a bucket with no calls"
    (answer_with_total ~buckets:(bucket ~calls:0 ~failures:0 ~deferred:0 ~p95:"3.5"));
  is_error "a failure in a bucket with no calls"
    (answer_with_total ~buckets:(bucket ~calls:0 ~failures:1 ~deferred:0 ~p95:"null"));
  is_error "more failed and deferred calls than calls"
    (answer_with_total ~buckets:(bucket ~calls:2 ~failures:2 ~deferred:1 ~p95:"1.0"));
  is_error "a negative failure count under a positive call count"
    (answer_with_total ~buckets:(bucket ~calls:2 ~failures:(-1) ~deferred:0 ~p95:"1.0"));
  is_error "a quoted call count"
    (answer_with_total
       ~buckets:
         {|{"start":1.0,"callCount":"2","failureCount":0,"deferredCount":0,"p95Ms":1.0}|});
  is_error "a quoted deferred count"
    (answer_with_total
       ~buckets:
         {|{"start":1.0,"callCount":2,"failureCount":0,"deferredCount":"1","p95Ms":1.0}|});
  is_error "a quoted p95"
    (answer_with_total ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:{|"12.5"|}));
  is_error "a quoted NaN p95"
    (answer_with_total ~buckets:(bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:{|"NaN"|}));
  is_error "a quoted start"
    (answer_with_total
       ~buckets:
         {|{"start":"1.0","callCount":2,"failureCount":0,"deferredCount":0,"p95Ms":1.0}|});
  is_error "a quoted generatedAt"
    (Yojson.Safe.from_string
       (Printf.sprintf
          {|{"data":{"toolSeries":{"generatedAt":"1790002800.0","buckets":[%s]}}}|}
          (bucket ~calls:2 ~failures:0 ~deferred:0 ~p95:"1.0")));
  is_error "a count missing"
    (answer_with_total
       ~buckets:{|{"start":1.0,"callCount":2,"failureCount":0,"p95Ms":1.0}|})

let test_summary_live_roundtrip_via_atdgen () =
  let unfiltered_path =
    Wire.path ~bucket:`Hour ~since_hours:24 ()
  in
  let json, saw = ask_path ~fixture:summary_series unfiltered_path in
  Alcotest.check saw_t "unfiltered summary omits toolName"
    [ ((24.0, Series.Hour), (None, None)) ] saw;
  let summary = decode_summary_ok ~bucket_width:`Hour "unfiltered" json in
  let streamed = Series.to_json ~generated_at:until summary_series |> Wire.decode_stream |> ok in
  Alcotest.(check bool) "the same measurement survives both transports" true (summary = streamed);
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
       (fun (b : Wire.bucket) -> b.activity)
       summary.series.buckets
   with
   | [ Wire.Series_active a; Wire.Series_active d; Wire.Series_idle ]
     ->
       Alcotest.(check (list int)) "first bucket counts" [ 22; 21; 0 ]
         [ a.calls; a.failures; a.deferred ];
       Alcotest.(check (float 0.0)) "first bucket p95" 210.0 a.p95_ms;
       Alcotest.(check (list int)) "second bucket counts" [ 3; 0; 3 ]
         [ d.calls; d.failures; d.deferred ];
       Alcotest.(check (float 0.0)) "second bucket p95" 250.0 d.p95_ms
   | _ -> Alcotest.fail "expected active, active and idle buckets");
  let filtered_path =
    Wire.path ~bucket:`Day ~since_hours:168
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

let test_unreadable_summary_answers_are_errors () =
  let base_bucket = bucket ~calls:2 ~failures:1 ~deferred:0 ~p95:"12.5" in
  let is_error label json =
    match
      Wire.decode_graphql ~bucket_width:`Hour json
    with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  (match
     Wire.decode_graphql ~bucket_width:`Hour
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

let test_shared_series_contract () =
  let replace key value = function
    | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
    | _ -> Alcotest.fail "expected an object"
  in
  let body = Series.to_json ~generated_at:until summary_series in
  let anonymous =
    match body with
    | `Assoc fields -> `Assoc (List.remove_assoc "tool" fields)
    | _ -> Alcotest.fail "expected the stream object"
  in
  List.iter (fun frame ->
    Alcotest.(check bool) "a missing or blank tool cannot become a fleet read" true
      (Result.is_error (Wire.decode_stream frame)))
    [ anonymous; replace "tool" (`String " ") body ];
  let named =
    Series.to_json ~generated_at:until ~tool_name:"tool_execute" summary_series
    |> Wire.decode_stream |> ok
  in
  Alcotest.(check (option string)) "a named frame keeps its scope"
    (Some "tool_execute") named.tool_filter;
  let total = Yojson.Safe.Util.member "total" body in
  let reject label field value =
    let t = replace field value total in
    Alcotest.(check bool) label true
      (Result.is_error (Wire.decode_stream (replace "total" t body)))
  in
  Alcotest.(check bool) "cannot estimate total p95 from buckets" true
    (Result.is_error (Wire.decode_stream (replace "total" `Null body)));
  reject "no silent zero on negative totals" "call_count" (`Int (-7));
  reject "no silent zero on a wrong type" "deferred_count" (`String "3");
  reject "every failure has a class or is unclassified" "failure_unclassified_count" (`Int 0);
  reject "ordered percentiles" "p50_ms" (`Float 300.);
  reject "active total without p95" "p95_ms" `Null;
  reject "missing breakdown" "failure_classes" `Null;
  reject "excess count cannot wrap" "failure_unclassified_count" (`Int max_int);
  let reject_bucket label data =
    Alcotest.(check bool) label true
      (Result.is_error (Wire.decode_graphql ~bucket_width:`Hour (summary_answer ~buckets:data ())))
  in
  reject_bucket "bucket calls exceed total"
    (bucket ~calls:8 ~failures:1 ~deferred:0 ~p95:"12.5");
  reject_bucket "bucket coverage is incomplete"
    (bucket ~calls:1 ~failures:1 ~deferred:0 ~p95:"12.5");
  reject_bucket "different deferred total"
    (bucket ~calls:2 ~failures:1 ~deferred:1 ~p95:"12.5");
  reject_bucket "overflowing counts"
    (bucket ~calls:2 ~failures:max_int ~deferred:3 ~p95:"12.5")

let () =
  Alcotest.run "TUI GraphQL tool series"
    [ ( "contract"
      , [ Alcotest.test_case "the query fits the GET budget" `Quick
            test_query_fits_get_budget
        ; Alcotest.test_case "the stream and GraphQL enforce the same totals" `Quick
            test_shared_series_contract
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
