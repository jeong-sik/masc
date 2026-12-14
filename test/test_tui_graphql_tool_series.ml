(** TUI GraphQL [Query.toolSeries] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/tool_series_graphql/tool_series_graphql.atd] against
    the live [Masc.Graphql_api.handle_query] and decodes the server's answer
    through [Masc_tui_protocol.Wire_runtime.decode_tool_series_chart]. A field
    the ATD selects that the schema does not have fails the live case. The
    width and the span reach the server's reader as the TUI wrote them, and the
    bucket rule the chart relies on (a call needs a p95, a failure needs a
    call) holds on this path as on the REST one. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Series = Tool_metrics_series
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Series_query = Masc_tui_protocol.Tool_series_graphql_query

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
  Alcotest.(check bool) "the filtered read keeps the REST path" true
    (String.starts_with
       ~prefix:"/api/v1/tool-metrics/series?bucket=hour&since_hours=24&tool="
       (Wire_runtime.tool_series_filtered_path ~bucket:`Hour ~since_hours:24
          ~tool:"tool_execute" ()))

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

let () =
  Alcotest.run "TUI GraphQL tool series"
    [ ( "contract"
      , [ Alcotest.test_case "the query fits the GET budget" `Quick
            test_query_fits_get_budget
        ; Alcotest.test_case "the server's answer decodes through atdgen" `Quick
            test_live_roundtrip_via_atdgen
        ; Alcotest.test_case "filtered args, windowSince, total and topByTime resolve"
            `Quick test_filtered_tool_series_args_and_totals
        ; Alcotest.test_case "an unreadable answer is an error" `Quick
            test_unreadable_answers_are_errors
        ] )
    ]
