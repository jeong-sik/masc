(** Tests for Tool_metrics_series — hourly and daily totals of tool calls.

    A series that puts a call in the wrong hour, or counts a day twice, draws a
    wrong chart without failing anywhere. These cases pin where each call lands
    and which numbers a bucket reports. *)

module S = Tool_metrics_series

let hour = 3600.0
let day = 86400.0
let seoul_offset_min = 540
let kolkata_offset_min = 330
let new_york_offset_min = -300
let st_johns_offset_min = -210

(* 2026-11-04 00:00:00 UTC *)
let utc_midnight = 1793750400.0

(* 2026-11-05 00:00:00 in Seoul, which is 2026-11-04 15:00:00 UTC. *)
let seoul_midnight = 1793804400.0

let window_exn ~since ~until ~width ~offset =
  match S.window ~since ~until ~width ~utc_offset_min:offset with
  | Ok window -> window
  | Error error -> Alcotest.failf "window: %s" error
;;

let sample ?(disposition = S.Completed) ?failure_class ?caller ~ts ~tool duration_ms : S.sample =
  { ts; tool_name = tool; disposition; duration_ms; result_bytes = None; failure_class; caller }
;;

let add_exn builder sample =
  match S.add builder sample with
  | Ok () -> ()
  | Error error -> Alcotest.failf "add: %s" error
;;

let series_of window samples =
  let builder = S.builder window in
  List.iter (add_exn builder) samples;
  S.finish builder
;;

let starts (series : S.t) = List.map (fun (bucket : S.bucket) -> bucket.start) series.buckets

let calls (series : S.t) =
  List.map (fun (bucket : S.bucket) -> bucket.summary.call_count) series.buckets
;;

let option_float = Alcotest.(option (float 0.0))
let minute_ms = 60_000.0

let long_counts (series : S.t) =
  List.map (fun (bucket : S.bucket) -> bucket.summary.long_count) series.buckets
;;

let long_times (series : S.t) =
  List.map (fun (bucket : S.bucket) -> bucket.summary.long_total_ms) series.buckets
;;

let test_window_rejects_what_it_cannot_chart () =
  let rejected label result =
    match result with
    | Ok _ -> Alcotest.failf "%s: expected an error" label
    | Error _ -> ()
  in
  let ask ?(width = S.Hour) ?(offset = 0) since until =
    S.window ~since ~until ~width ~utc_offset_min:offset
  in
  rejected "empty window" (ask utc_midnight utc_midnight);
  rejected "reversed window" (ask (utc_midnight +. hour) utc_midnight);
  rejected "not finite" (ask Float.nan utc_midnight);
  rejected "negative start" (ask (-1.0) utc_midnight);
  rejected
    "longer than the limit"
    (ask utc_midnight (utc_midnight +. (Float.of_int (S.max_window_days + 1) *. day)));
  rejected "offset east of +14h" (ask ~offset:((14 * 60) + 1) utc_midnight (utc_midnight +. hour));
  rejected "offset outside the range, including min_int"
    (ask ~offset:min_int utc_midnight (utc_midnight +. hour));
  rejected "offset west of -14h" (ask ~offset:(-((14 * 60) + 1)) utc_midnight (utc_midnight +. hour));
  let longest = utc_midnight +. (Float.of_int S.max_window_days *. day) in
  match ask utc_midnight longest with
  | Ok _ -> ()
  | Error error -> Alcotest.failf "a window of the longest allowed length: %s" error
;;

let test_day_buckets_follow_the_viewers_clock () =
  let since = seoul_midnight -. day in
  let window =
    window_exn ~since ~until:(since +. (3.0 *. day)) ~width:S.Day ~offset:seoul_offset_min
  in
  let series =
    series_of
      window
      [ sample ~ts:(seoul_midnight -. 1.0) ~tool:"a" 10.0
      ; sample ~ts:seoul_midnight ~tool:"a" 20.0
      ]
  in
  Alcotest.(check (list (float 0.0)))
    "each bucket starts at midnight in Seoul"
    [ since; since +. day; since +. (2.0 *. day) ]
    (starts series);
  Alcotest.(check (list int))
    "the call before midnight and the call after it land in different days"
    [ 1; 1; 0 ]
    (calls series)
;;

let test_hour_buckets_follow_a_half_hour_offset () =
  (* Kolkata is UTC+05:30, so its hours start 30 minutes into a UTC hour. *)
  let since = utc_midnight +. (11.5 *. hour) in
  let window =
    window_exn ~since ~until:(since +. (3.0 *. hour)) ~width:S.Hour ~offset:kolkata_offset_min
  in
  let series =
    series_of
      window
      [ sample ~ts:(utc_midnight +. (12.0 *. hour) +. 600.0) ~tool:"a" 1.0
      ; sample ~ts:(utc_midnight +. (12.0 *. hour) +. 2400.0) ~tool:"a" 1.0
      ]
  in
  Alcotest.(check (list (float 0.0)))
    "buckets start at :30 UTC"
    [ since; since +. hour; since +. (2.0 *. hour) ]
    (starts series);
  Alcotest.(check (list int)) "12:10 UTC and 12:40 UTC are in different hours" [ 1; 1; 0 ] (calls series)
;;

(* West of Greenwich the offset is negative and a local day starts after UTC
   midnight. A bucket start that applied the offset with the wrong sign would
   be off by twice the offset here, and the east cases above would not show it. *)
let test_buckets_west_of_utc_start_after_utc_midnight () =
  let new_york_midnight = utc_midnight +. (5.0 *. hour) in
  let day_since = new_york_midnight -. day in
  let days =
    series_of
      (window_exn ~since:day_since ~until:(day_since +. (3.0 *. day)) ~width:S.Day ~offset:new_york_offset_min)
      [ sample ~ts:(new_york_midnight -. 1.0) ~tool:"a" 10.0
      ; sample ~ts:new_york_midnight ~tool:"a" 20.0
      ]
  in
  Alcotest.(check (list (float 0.0)))
    "each day starts at midnight in New York, 05:00 UTC"
    [ day_since; day_since +. day; day_since +. (2.0 *. day) ]
    (starts days);
  Alcotest.(check (list int)) "the calls on either side of local midnight land in different days" [ 1; 1; 0 ] (calls days);
  (* St. John's is UTC-03:30, so its hours start 30 minutes into a UTC hour. *)
  let hour_since = utc_midnight +. (11.5 *. hour) in
  let hours =
    series_of
      (window_exn ~since:hour_since ~until:(hour_since +. (3.0 *. hour)) ~width:S.Hour ~offset:st_johns_offset_min)
      [ sample ~ts:(utc_midnight +. (12.0 *. hour) +. 600.0) ~tool:"a" 1.0
      ; sample ~ts:(utc_midnight +. (12.0 *. hour) +. 2400.0) ~tool:"a" 1.0
      ]
  in
  Alcotest.(check (list (float 0.0)))
    "hours start at :30 UTC"
    [ hour_since; hour_since +. hour; hour_since +. (2.0 *. hour) ]
    (starts hours);
  Alcotest.(check (list int)) "12:10 UTC and 12:40 UTC are in different hours" [ 1; 1; 0 ] (calls hours)
;;

let test_a_window_that_starts_mid_bucket_includes_that_bucket () =
  let since = utc_midnight +. (0.5 *. hour) in
  let until = utc_midnight +. (4.5 *. hour) in
  let window = window_exn ~since ~until ~width:S.Hour ~offset:0 in
  let series =
    series_of
      window
      [ sample ~ts:since ~tool:"a" 1.0; sample ~ts:(Float.pred until) ~tool:"a" 1.0 ]
  in
  Alcotest.(check (list (float 0.0)))
    "the first and the last bucket are whole hours"
    [ utc_midnight
    ; utc_midnight +. hour
    ; utc_midnight +. (2.0 *. hour)
    ; utc_midnight +. (3.0 *. hour)
    ; utc_midnight +. (4.0 *. hour)
    ]
    (starts series);
  Alcotest.(check (list int)) "the two edge calls count" [ 1; 0; 0; 0; 1 ] (calls series)
;;

let test_a_bucket_with_no_calls_has_no_latency () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. (2.0 *. hour)) ~width:S.Hour ~offset:0
  in
  let series = series_of window [ sample ~ts:(utc_midnight +. hour) ~tool:"a" 40.0 ] in
  match series.buckets with
  | [ idle; busy ] ->
    Alcotest.(check int) "idle bucket has zero calls" 0 idle.summary.call_count;
    Alcotest.(check option_float) "idle p50" None idle.summary.p50_ms;
    Alcotest.(check option_float) "idle p95" None idle.summary.p95_ms;
    Alcotest.(check option_float) "idle max" None idle.summary.max_ms;
    Alcotest.(check option_float) "busy p95" (Some 40.0) busy.summary.p95_ms
  | other -> Alcotest.failf "expected two buckets, got %d" (List.length other)
;;

let test_samples_outside_the_window_or_with_bad_durations_are_refused () =
  let until = utc_midnight +. hour in
  let window = window_exn ~since:utc_midnight ~until ~width:S.Hour ~offset:0 in
  let builder = S.builder window in
  let refused label sample =
    match S.add builder sample with
    | Ok () -> Alcotest.failf "%s: expected an error" label
    | Error _ -> ()
  in
  refused "before the window" (sample ~ts:(utc_midnight -. 1.0) ~tool:"a" 1.0);
  refused "at the end, which is excluded" (sample ~ts:until ~tool:"a" 1.0);
  refused "negative duration" (sample ~ts:utc_midnight ~tool:"a" (-1.0));
  refused "duration not finite" (sample ~ts:utc_midnight ~tool:"a" Float.nan);
  add_exn builder (sample ~ts:utc_midnight ~tool:"a" 5.0);
  let series = S.finish builder in
  Alcotest.(check int) "only the accepted call is counted" 1 series.total.call_count
;;

let test_store_and_projections_agree_on_durations () =
  let window = window_exn ~since:utc_midnight ~until:(utc_midnight +. hour)
      ~width:S.Hour ~offset:0 in
  let builder = S.builder window in
  List.iter
    (fun value ->
      let valid = Float.is_finite value && value >= 0. in
      let name = if valid then "observed" else "invalid" in
      let call = sample ~ts:utc_midnight ~tool:name ~caller:name value in
      Alcotest.(check bool) "store validation" valid (Result.is_ok (S.validate_sample call));
      Alcotest.(check bool) "aggregation" valid (Result.is_ok (S.add builder call)))
    [ Float.nan; 0.; Float.infinity; -0.; 3.; -1.; 3.; Float.neg_infinity; 8. ];
  let series = S.finish builder in
  match series.buckets, series.top_by_time, series.by_caller with
  | [ bucket ], [ tool ], [ caller ] ->
    List.iter
      (fun (stat : S.stat) ->
        Alcotest.(check int) "same observations" 5 stat.call_count;
        Alcotest.(check option_float) "median" (Some 3.) stat.p50_ms;
        Alcotest.(check option_float) "tail" (Some 8.) stat.p95_ms)
      [ series.total; bucket.summary; tool.usage; caller.usage ]
  | _ -> Alcotest.fail "invalid samples must not create groups"
;;

let test_overflow_does_not_mutate_the_builder () =
  let window = window_exn ~since:utc_midnight ~until:(utc_midnight +. 2. *. hour)
      ~width:S.Hour ~offset:0 in
  let builder = S.builder window in
  let call tool seconds duration_ms bytes =
    { (sample ~ts:(utc_midnight +. seconds) ~tool ~caller:tool duration_ms) with
      result_bytes = Some bytes }
  in
  add_exn builder (call "a" 0. Float.max_float (max_int - 1));
  let before = S.finish builder in
  let reject label row =
    Alcotest.(check bool) label true (Result.is_error (S.add builder row));
    Alcotest.(check bool) "all views retained" true (before = S.finish builder)
  in
  reject "elapsed time cannot become infinity" (call "b" hour Float.max_float 0);
  reject "byte total cannot wrap" (call "c" hour 0. 2);
  add_exn builder (call "d" hour 0. 1);
  let after = S.finish builder in
  Alcotest.(check int) "two accepted calls" 2 after.total.call_count;
  Alcotest.(check int) "exact byte boundary" max_int after.total.result_bytes_total;
  Alcotest.(check bool) "duration stays finite" true
    (Float.is_finite after.total.total_ms && Float.is_finite after.total.long_total_ms)
;;

let test_failed_and_deferred_calls_are_counted_and_timed () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let series =
    series_of
      window
      [ sample ~ts:utc_midnight ~tool:"a" 10.0
      ; sample ~disposition:S.Failed ~ts:utc_midnight ~tool:"a" 30.0
      ; sample ~disposition:S.Failed ~ts:utc_midnight ~tool:"a" 50.0
      ; sample ~disposition:S.Deferred ~ts:utc_midnight ~tool:"a" 70.0
      ]
  in
  let total = series.total in
  Alcotest.(check (list int))
    "calls, failed, deferred"
    [ 4; 2; 1 ]
    [ total.call_count; total.failure_count; total.deferred_count ];
  Alcotest.(check (float 0.0)) "every disposition adds its duration" 160.0 total.total_ms;
  Alcotest.(check option_float) "max" (Some 70.0) total.max_ms
;;

(* The line between a short and a long call is one minute, the line of the
   Execute wait census. A call of exactly one minute is long, and so is a long
   call that failed or returned a receipt. *)
let test_a_call_of_one_minute_is_long () =
  Alcotest.(check (float 0.0)) "the line is one minute" minute_ms S.long_call_threshold_ms;
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let series =
    series_of
      window
      [ sample ~ts:utc_midnight ~tool:"a" (minute_ms -. 1.0)
      ; sample ~ts:utc_midnight ~tool:"a" minute_ms
      ; sample ~disposition:S.Failed ~ts:utc_midnight ~tool:"a" (2.0 *. minute_ms)
      ; sample ~disposition:S.Deferred ~ts:utc_midnight ~tool:"a" (3.0 *. minute_ms)
      ]
  in
  let total = series.total in
  Alcotest.(check int) "every call is counted" 4 total.call_count;
  Alcotest.(check int) "the call just under a minute is short" 3 total.long_count;
  Alcotest.(check (float 0.0))
    "the time of the long calls leaves the short call out"
    (6.0 *. minute_ms)
    total.long_total_ms;
  Alcotest.(check (float 0.0))
    "the total time still has the short call"
    ((6.0 *. minute_ms) +. (minute_ms -. 1.0))
    total.total_ms
;;

let test_long_calls_are_counted_per_bucket_and_per_tool () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. (3.0 *. hour)) ~width:S.Hour ~offset:0
  in
  let series =
    series_of
      window
      [ sample ~ts:utc_midnight ~tool:"wait" (5.0 *. minute_ms)
      ; sample ~ts:utc_midnight ~tool:"wait" (2.0 *. minute_ms)
      ; sample ~ts:utc_midnight ~tool:"read" 40.0
      ; sample ~ts:(utc_midnight +. (2.0 *. hour)) ~tool:"build" minute_ms
      ]
  in
  Alcotest.(check (list int)) "long calls per hour, none in the idle hour" [ 2; 0; 1 ] (long_counts series);
  Alcotest.(check (list (float 0.0)))
    "time inside the long calls per hour"
    [ 7.0 *. minute_ms; 0.0; minute_ms ]
    (long_times series);
  Alcotest.(check (list (pair string int)))
    "long calls per tool, longest total first"
    [ "wait", 2; "build", 1; "read", 0 ]
    (List.map (fun (tool : S.tool_usage) -> tool.name, tool.usage.long_count) series.top_by_time);
  Alcotest.(check int) "the window total adds the hours" 3 series.total.long_count
;;

(* The retained snapshot's p50 and p95 come from [Tool_metrics]. A series over
   the same calls has to report the same numbers, or the same tool reads
   differently on two panels. *)
let test_extracted_tool_ranks () =
  let open Tool_rank_laws in
  let check_rank percentile divisor count =
    let expected =
      if count <= 0 then None
      else
        (* p = 1 - 1/divisor. Round the omitted tail downward on a tie.
           Splitting the remainder also handles [max_int]. *)
        let last = count - 1 in
        let tail = last / divisor + Bool.to_int (last mod divisor > divisor / 2) in
        Some (last - tail)
    in
    Alcotest.(check (option int)) "ascending rank" expected (rank percentile count);
    (* For p = 1 - 1/d the first sample covering p of a population
       of n has floor(n/d) samples strictly to the right of its index. *)
    let coverage =
      if count <= 0 then None else Some (count - 1 - (count / divisor))
    in
    let adjacent =
      if count <= 0 then None
      else
        let last = count - 1 in
        let upper = last - (last / divisor) in
        let remainder = last mod divisor in
        if remainder = 0 then Some (upper, 0)
        else Some (upper - 1, 100 - (remainder * (100 / divisor)))
    in
    Alcotest.(check (option int)) "empirical CDF" coverage (nearest_rank percentile count);
    Alcotest.(check (option (pair int int))) "interpolation bracket" adjacent
      (linear_rank percentile count)
  in
  List.iter (fun (p, divisor) ->
    check_rank p divisor min_int;
    for residue = 0 to 100 do
      check_rank p divisor residue;
      check_rank p divisor (max_int - residue)
    done)
    [P50, 2; P90, 10; P95, 20; P99, 100];
  let cut = max_int - 1 in
  Alcotest.(check bool) "both positions precede the boundary" true
    (route 0 (cut - 1) cut = Lower);
  Alcotest.(check bool) "cut belongs to the upper half" true (route cut max_int cut = Upper);
  Alcotest.(check bool) "one position on each side" true (route 0 cut cut = Split)
;;

let test_measurement_workspace () =
  let module Samples = Measured_samples in
  let source = Samples.create () in
  let read = Samples.reader ~population:source in
  List.iter (Samples.add source) [ nan; infinity; neg_infinity; -1. ];
  Alcotest.(check bool) "only invalid observations" true (Option.is_none (read source));
  List.iter (Samples.add source) [ 0.; 3. ];
  let values t = Option.map (fun (s : Samples.summary) -> s.median, s.tail, s.maximum) (read t) in
  let check = Alcotest.(check (option (triple (float 0.) (float 0.) (float 0.)))) in
  check "measured zero participates" (Some (3., 3., 3.)) (values source);
  Alcotest.(check int) "only measured values" 2 (Samples.length source);
  let other = Samples.create () in
  List.iter (Samples.add other) [ 100.; 1.; 99.; 50.; 2. ];
  check "larger collection" (Some (50., 100., 100.)) (values other);
  Samples.add source 1.;
  check "later write" (Some (1., 3., 3.)) (values source)
;;

let test_duration_selection () =
  let window = window_exn ~since:utc_midnight ~until:(utc_midnight +. hour)
      ~width:S.Hour ~offset:0 in
  let run values =
    let builder = S.builder window in
    let add value =
      add_exn builder (sample ~ts:utc_midnight ~tool:"read" ~caller:"alpha" value)
    in
    List.iter add values;
    let check_summary samples =
      let sorted = Array.of_list samples in
      Array.sort Float.compare sorted;
      let count = Array.length sorted in
      let at p = Option.map (Array.get sorted) (Tool_rank_laws.rank p count) in
      let summary = S.finish builder in
      let check (s : S.stat) =
        Alcotest.(check int) "population" count s.call_count;
        Alcotest.check option_float "median" (at P50) s.p50_ms;
        Alcotest.check option_float "tail" (at P95) s.p95_ms;
        Alcotest.check option_float "peak"
          (if count = 0 then None else Some sorted.(count - 1)) s.max_ms
      in
      check summary.total;
      check (List.hd summary.buckets).summary;
      List.iter (fun (row : S.tool_usage) -> check row.usage) summary.top_by_time;
      List.iter (fun (row : S.caller_usage) -> check row.usage) summary.by_caller;
      Alcotest.(check bool) "finalization leaves the builder intact" true
        (summary = S.finish builder);
      summary
    in
    let first = check_summary values in
    add 1.;
    ignore (check_summary (1. :: values));
    Alcotest.(check int) "later samples do not mutate earlier observations"
      (List.length values) first.total.call_count
  in
  let edges = [0.; -0.; Float.succ 0.; Float.pred Float.min_float; Float.min_float;
               Float.pred 1.; 1.; Float.succ 1.; Float.max_float] in
  List.iter run
    [ []; [0.]; [0.; -0.]; [2.; 1.]; edges; List.rev edges
    ; [3.; 3.; 3.; 3.; 3.]; [2.; 2.; 1.; 4.; 2.; 2.; 1.]
    ; List.init 64 (fun i -> Int64.float_of_bits (Int64.shift_left 1L (i mod 62))) ]
;;

let test_percentiles_match_tool_metrics () =
  let random = Random.State.make [| 0x5e51e5; 0x32009 |] in
  let durations = List.init 5_000 (fun _ -> Float.of_int (Random.State.int random 10_000)) in
  let installed =
    Tool_metrics.replace_samples (fun add ->
      List.iter
        (fun duration_ms ->
           add { Tool_metrics.tool_name = "parity"; disposition = Tool_metrics.Completed; duration_ms })
        durations;
      (Ok () : (unit, string) result))
  in
  (match installed with
   | Ok () -> ()
   | Error error -> Alcotest.failf "install samples: %s" error);
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let series =
    series_of window (List.map (fun duration_ms -> sample ~ts:utc_midnight ~tool:"parity" duration_ms) durations)
  in
  let expected =
    match Tool_metrics.stats_for "parity" with
    | Some { latency = Some stats; _ } -> stats
    | Some _ | None -> Alcotest.fail "Tool_metrics has no timings for the tool"
  in
  Alcotest.(check option_float) "p50" (Some expected.p50_ms) series.total.p50_ms;
  Alcotest.(check option_float) "p95" (Some expected.p95_ms) series.total.p95_ms;
  Tool_metrics.clear ()
;;

let test_top_tools_are_ordered_by_time_spent () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let quiet =
    List.init 22 (fun index -> sample ~ts:utc_midnight ~tool:(Printf.sprintf "quiet-%02d" index) 1.0)
  in
  let series =
    series_of
      window
      (quiet
       @ [ sample ~ts:utc_midnight ~tool:"tie-b" 10.0
         ; sample ~ts:utc_midnight ~tool:"tie-a" 10.0
         ; sample ~ts:utc_midnight ~tool:"slow" 1_000.0
         ])
  in
  Alcotest.(check int) "keeps the limit" S.top_tool_limit (List.length series.top_by_time);
  Alcotest.(check (list string))
    "longest first, equal time by name"
    [ "slow"; "tie-a"; "tie-b" ]
    (List.filteri (fun index _ -> index < 3) (List.map (fun (tool : S.tool_usage) -> tool.name) series.top_by_time));
  Alcotest.(check int) "the total still counts every tool" 25 series.total.call_count
;;

let test_names_parse_into_closed_types () =
  let is_error = function
    | Ok _ -> false
    | Error _ -> true
  in
  Alcotest.(check bool) "hour" true (S.width_of_string "hour" = Ok S.Hour);
  Alcotest.(check bool) "day" true (S.width_of_string "day" = Ok S.Day);
  Alcotest.(check bool) "week is not a width" true (is_error (S.width_of_string "week"));
  Alcotest.(check bool) "failed" true (S.disposition_of_string "failed" = Ok S.Failed);
  Alcotest.(check bool) "unknown disposition" true (is_error (S.disposition_of_string "skipped"))
;;

let test_json_carries_null_for_a_bucket_with_no_calls () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. (2.0 *. hour)) ~width:S.Hour ~offset:0
  in
  let series = series_of window [ sample ~ts:(utc_midnight +. hour) ~tool:"a" 40.0 ] in
  let json =
    S.to_json
      ~generated_at:utc_midnight
      ~tool_name:"a"
      ~public_names:(fun name -> [ "Public" ^ name ])
      series
  in
  let open Yojson.Safe.Util in
  let since, until = S.window_bounds window in
  Alcotest.(check (float 0.0)) "window since" since (json |> member "window" |> member "since" |> to_float);
  Alcotest.(check (float 0.0)) "window until" until (json |> member "window" |> member "until" |> to_float);
  Alcotest.(check string) "tool filter is echoed" "a" (json |> member "tool" |> to_string);
  Alcotest.(check (list string))
    "the tool row lists the public names"
    [ "Publica" ]
    (json |> member "top_by_time" |> to_list |> List.hd |> member "public_names" |> to_list |> List.map to_string);
  Alcotest.(check int) "bucket width in seconds" 3600 (json |> member "window" |> member "bucket_seconds" |> to_int);
  match json |> member "buckets" |> to_list with
  | [ idle; busy ] ->
    Alcotest.(check bool) "idle p95 is null" true (member "p95_ms" idle = `Null);
    Alcotest.(check (float 0.0)) "busy p95" 40.0 (member "p95_ms" busy |> to_float)
  | other -> Alcotest.failf "expected two buckets, got %d" (List.length other)
;;

(* A dashboard that read [long_count] as absent would draw no long call at
   all. Every row of the answer carries both numbers, zero for an idle hour,
   and the answer names the line they were counted from. *)
let test_json_counts_long_calls_in_every_row_and_names_the_line () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. (2.0 *. hour)) ~width:S.Hour ~offset:0
  in
  (* A short call beside the long one: the counts and the times of the long calls
     differ from those of all calls, so a field read from the wrong one shows. *)
  let series =
    series_of
      window
      [ sample ~ts:(utc_midnight +. hour) ~tool:"a" (1.5 *. minute_ms)
      ; sample ~ts:(utc_midnight +. hour) ~tool:"a" 30.0
      ]
  in
  let json = S.to_json ~generated_at:utc_midnight series in
  let open Yojson.Safe.Util in
  Alcotest.(check (float 0.0)) "the line a long call starts at" minute_ms (json |> member "long_call_ms" |> to_float);
  let long_fields row = member "long_count" row, member "long_total_ms" row in
  let json_value = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
  let json_pair = Alcotest.pair json_value json_value in
  let one_long = `Int 1, `Float (1.5 *. minute_ms) in
  Alcotest.check json_pair "window total" one_long (long_fields (member "total" json));
  (match json |> member "buckets" |> to_list with
   | [ idle; busy ] ->
     Alcotest.check json_pair "an idle hour is zero, not null" (`Int 0, `Float 0.0) (long_fields idle);
     Alcotest.check json_pair "a busy hour" one_long (long_fields busy)
   | other -> Alcotest.failf "expected two buckets, got %d" (List.length other));
  match json |> member "top_by_time" |> to_list with
  | [ row ] -> Alcotest.check json_pair "a tool row" one_long (long_fields row)
  | other -> Alcotest.failf "expected one tool row, got %d" (List.length other)
;;

let sized ?bytes ~ts ~tool duration_ms : S.sample =
  { (sample ~ts ~tool duration_ms) with result_bytes = bytes }
;;

let byte_totals (series : S.t) =
  List.map (fun (bucket : S.bucket) -> bucket.summary.result_bytes_total) series.buckets
;;

let observed_counts (series : S.t) =
  List.map (fun (bucket : S.bucket) -> bucket.summary.result_observed_count) series.buckets
;;

let byte_maxes (series : S.t) =
  List.map (fun (bucket : S.bucket) -> bucket.summary.result_bytes_max) series.buckets
;;

let tool_usage (series : S.t) name =
  match List.find_opt (fun (tool : S.tool_usage) -> String.equal tool.name name) series.top_by_time with
  | Some tool -> tool.usage
  | None -> Alcotest.failf "no row for tool %s" name
;;

let test_result_sizes_are_summed_where_they_are_known () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. (3.0 *. hour)) ~width:S.Hour ~offset:0
  in
  let series =
    series_of
      window
      [ sized ~bytes:100 ~ts:utc_midnight ~tool:"a" 10.0
      ; sized ~bytes:300 ~ts:utc_midnight ~tool:"a" 10.0
      ; sized ~ts:utc_midnight ~tool:"b" 10.0
      ; sized ~bytes:0 ~ts:(utc_midnight +. (2.0 *. hour)) ~tool:"b" 10.0
      ]
  in
  Alcotest.(check (list int)) "calls per hour" [ 3; 0; 1 ] (calls series);
  Alcotest.(check (list int)) "calls with a size per hour" [ 2; 0; 1 ] (observed_counts series);
  Alcotest.(check (list int)) "bytes per hour" [ 400; 0; 0 ] (byte_totals series);
  (* An hour whose only size is 0 is observed; an hour with no size is not. *)
  Alcotest.(check (list (option int)))
    "largest result per hour"
    [ Some 300; None; Some 0 ]
    (byte_maxes series);
  Alcotest.(check int) "calls with a size in the window" 3 series.total.result_observed_count;
  Alcotest.(check int) "bytes in the window" 400 series.total.result_bytes_total;
  let a = tool_usage series "a" in
  Alcotest.(check (pair int int)) "tool a: sized calls and bytes" (2, 400) (a.result_observed_count, a.result_bytes_total);
  let b = tool_usage series "b" in
  Alcotest.(check (pair int int)) "tool b: sized calls and bytes" (1, 0) (b.result_observed_count, b.result_bytes_total);
  Alcotest.(check (option int)) "tool b: a size of zero is a largest result of zero" (Some 0) b.result_bytes_max
;;

let test_a_negative_result_size_is_refused () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let builder = S.builder window in
  (match S.add builder (sized ~bytes:(-1) ~ts:utc_midnight ~tool:"a" 1.0) with
   | Error _ -> ()
   | Ok () -> Alcotest.fail "a negative size was counted");
  let series = S.finish builder in
  Alcotest.(check int) "nothing counted" 0 series.total.call_count
;;

let test_failures_are_counted_by_class_and_unclassified_ones_apart () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let failed ?failure_class tool = sample ~disposition:S.Failed ?failure_class ~ts:utc_midnight ~tool 1.0 in
  let series =
    series_of
      window
      [ failed ~failure_class:Tool_result.Dependency_unavailable "a"
      ; failed ~failure_class:Tool_result.Dependency_unavailable "a"
      ; failed ~failure_class:Tool_result.Policy_rejection "b"
      ; failed "b"
      ; sample ~ts:utc_midnight ~tool:"a" 1.0
      ]
  in
  let total = series.total in
  Alcotest.(check (list int))
    "failures, then each class, then the unclassified"
    [ 4; 2; 1; 0; 0; 0; 1 ]
    [ total.failure_count
    ; total.failure_classes.dependency_unavailable
    ; total.failure_classes.policy_rejection
    ; total.failure_classes.runtime_failure
    ; total.failure_classes.workflow_rejection
    ; total.failure_classes.operator_cancelled
    ; total.failure_unclassified_count
    ];
  let json = S.to_json ~generated_at:0.0 series in
  let total_json = Yojson.Safe.Util.(json |> member "total") in
  Alcotest.(check (list (pair string int)))
    "the json names each class as Tool_result does"
    [ "dependency_unavailable", 2
    ; "policy_rejection", 1
    ; "runtime_failure", 0
    ; "workflow_rejection", 0
    ; "operator_cancelled", 0
    ]
    Yojson.Safe.Util.(
      total_json |> member "failure_classes" |> to_assoc |> List.map (fun (key, value) -> key, to_int value))
;;

let test_callers_are_counted_apart_and_calls_without_one_are_left_out () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let call ?(disposition = S.Completed) ?caller () =
    sample ~disposition ?caller ~ts:utc_midnight ~tool:"a" 1.0
  in
  let series =
    series_of
      window
      [ call ~caller:"quiet" ()
      ; call ~caller:"busy" ()
      ; call ~caller:"busy" ()
      ; call ~disposition:S.Failed ~caller:"flaky" ()
      ; call ~disposition:S.Failed ~caller:"flaky" ()
      ; call ~disposition:S.Failed ~caller:"busy" ()
      ; call ()
      ; call ~disposition:S.Failed ()
      ]
  in
  Alcotest.(check (list (triple string int int)))
    "most failures first, then most calls"
    [ "flaky", 2, 2; "busy", 3, 1; "quiet", 1, 0 ]
    (List.map
       (fun (row : S.caller_usage) -> row.caller, row.usage.call_count, row.usage.failure_count)
       series.by_caller);
  Alcotest.(check int) "the calls with no caller" 2 series.caller_unobserved_count;
  Alcotest.(check int)
    "every call is a Keeper's or unobserved"
    series.total.call_count
    (series.caller_unobserved_count
     + List.fold_left (fun sum (row : S.caller_usage) -> sum + row.usage.call_count) 0 series.by_caller);
  let json = S.to_json ~generated_at:0.0 series in
  Alcotest.(check (list string))
    "the json names the Keepers in the same order"
    [ "flaky"; "busy"; "quiet" ]
    Yojson.Safe.Util.(json |> member "by_caller" |> to_list |> List.map (fun row -> row |> member "caller" |> to_string));
  Alcotest.(check int)
    "and counts the calls with no caller"
    2
    Yojson.Safe.Util.(json |> member "caller_unobserved_count" |> to_int)
;;

let test_disjoint_callers () =
  let window = window_exn ~since:utc_midnight ~until:(utc_midnight +. day) ~width:S.Hour ~offset:0 in
  let call caller disposition duration_ms result_bytes failure_class =
    { (sample ~caller ~ts:utc_midnight ~tool:"read" ~disposition duration_ms) with
      result_bytes; failure_class }
  in
  let calls =
    [ call "alpha" S.Completed 10. (Some 8) None
    ; call "alpha" S.Failed 20. None (Some Tool_result.Operator_cancelled)
    ; call "beta" S.Deferred 0. (Some 0) None
    ; call "beta" S.Failed S.long_call_threshold_ms (Some 16) None
    ; call "gamma" S.Failed 5. (Some 1) (Some Tool_result.Dependency_unavailable)
    ]
  in
  let check samples =
    let series = series_of window samples in
    let combined =
      List.fold_left
        (fun acc (row : S.caller_usage) -> Result.get_ok (S.merge_disjoint acc row.usage))
        S.empty_stat series.by_caller
    in
    let totals (s : S.stat) =
      s.call_count, s.failure_count, s.failure_classes, s.failure_unclassified_count,
      s.deferred_count, s.total_ms, s.max_ms, s.long_count, s.long_total_ms,
      s.result_observed_count, s.result_bytes_total, s.result_bytes_max
    in
    Alcotest.(check bool) "disjoint totals agree with the raw samples" true
      (totals series.total = totals combined);
    (match series.by_caller with
     | [] | [ _ ] -> Alcotest.(check bool) "keep exact ranks" true (combined = series.total)
     | _ :: _ :: _ -> Alcotest.(check bool) "cannot combine ranks" true
         (combined.p50_ms = None && combined.p95_ms = None));
    Alcotest.(check bool) "an idle Keeper does not erase observations" true
      (S.merge_disjoint combined S.empty_stat = Ok combined)
  in
  List.iter check [ []; List.take 2 calls; calls; List.rev calls ]
;;

let test_disjoint_totals_are_checked () =
  let window = window_exn ~since:utc_midnight ~until:(utc_midnight +. day)
      ~width:S.Hour ~offset:0 in
  let one duration bytes =
    let call = sized ~bytes ~ts:utc_midnight ~tool:"a" duration in
    (series_of window [call]).total
  in
  let refuse reason a b =
    Alcotest.(check bool) reason true (Result.is_error (S.merge_disjoint a b))
  in
  refuse "duration" (one Float.max_float 0) (one Float.max_float 0);
  refuse "result bytes" (one 0. max_int) (one 0. 1);
  let rec double stats =
    if stats.S.call_count > max_int / 2 then refuse "call count" stats stats
    else double (S.merge_disjoint stats stats |> Result.get_ok)
  in
  double (one 0. 0)
;;

let test_by_caller_keeps_the_limit_without_hiding_calls () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let callers = List.init (S.top_caller_limit + 5) (Printf.sprintf "keeper-%02d") in
  let samples = List.map (fun caller -> sample ~caller ~ts:utc_midnight ~tool:"a" 1.0) callers in
  let series = series_of window samples in
  Alcotest.(check int) "keeps the limit" S.top_caller_limit (List.length series.by_caller);
  Alcotest.(check int)
    "a Keeper cut from the list is not a call without a caller"
    0
    series.caller_unobserved_count;
  let builder = S.builder window in
  List.iter (add_exn builder) samples;
  let all_callers = S.finish ~max_callers:None builder in
  Alcotest.(check int)
    "max_callers:None retains every caller"
    (S.top_caller_limit + 5)
    (List.length all_callers.by_caller)
;;

let test_a_class_on_a_call_that_did_not_fail_is_refused () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
  in
  let builder = S.builder window in
  List.iter
    (fun disposition ->
       match
         S.add
           builder
           (sample ~disposition ~failure_class:Tool_result.Runtime_failure ~ts:utc_midnight ~tool:"a" 1.0)
       with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "a class on a call that did not fail was counted")
    [ S.Completed; S.Deferred ];
  Alcotest.(check int) "nothing counted" 0 (S.finish builder).total.call_count
;;

let test_json_carries_result_sizes_and_null_for_unsized_buckets () =
  let window =
    window_exn ~since:utc_midnight ~until:(utc_midnight +. (2.0 *. hour)) ~width:S.Hour ~offset:0
  in
  let series =
    series_of
      window
      [ sized ~bytes:40 ~ts:(utc_midnight +. hour) ~tool:"a" 1.0
      ; sized ~bytes:60 ~ts:(utc_midnight +. hour) ~tool:"a" 1.0
      ; sized ~ts:(utc_midnight +. hour) ~tool:"a" 1.0
      ]
  in
  let json = S.to_json ~generated_at:utc_midnight series in
  let open Yojson.Safe.Util in
  let json_value = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
  let size_fields row =
    ( member "result_observed_count" row
    , member "result_bytes_total" row
    , member "result_bytes_max" row )
  in
  let triple = Alcotest.triple json_value json_value json_value in
  let busy = `Int 2, `Int 100, `Int 60 in
  Alcotest.check triple "window total" busy (size_fields (member "total" json));
  (match json |> member "buckets" |> to_list with
   | [ idle; busy_hour ] ->
     Alcotest.check triple "an hour with no call has no size, not a zero size" (`Int 0, `Int 0, `Null) (size_fields idle);
     Alcotest.check triple "an hour with sized calls" busy (size_fields busy_hour)
   | other -> Alcotest.failf "expected two buckets, got %d" (List.length other));
  match json |> member "top_by_time" |> to_list with
  | [ row ] -> Alcotest.check triple "a tool row" busy (size_fields row)
  | other -> Alcotest.failf "expected one tool row, got %d" (List.length other)
;;

(* The store: rows written by [insert] come back through [read_series]. *)

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let with_masc_root f =
  let base = Filename.temp_dir "tool-metrics-series-" "" in
  Fun.protect
    ~finally:(fun () ->
      Tool_metrics_store.reset_for_testing ();
      rm_rf base)
    (fun () ->
       Tool_metrics_store.reset_for_testing ();
       Eio_main.run (fun env ->
         Fs_compat.set_fs (Eio.Stdenv.fs env);
         Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
           f ~masc_root:(Filename.concat base ".masc"))))
;;

let insert_exn
      ?(result_bytes = 0)
      ?failure_class
      ?caller
      ~masc_root
      ~record_id
      ~ts
      ~tool_name
      ~disposition
      duration_ms
  =
  match
    Tool_metrics_store.insert
      ~masc_root
      ~result_bytes
      ~failure_class
      ?caller
      { Tool_metrics_store.record_id; ts; tool_name; disposition; duration_ms }
  with
  | Ok () -> ()
  | Error error -> Alcotest.failf "insert: %s" error
;;

let read_series_exn ~masc_root ~window ?tool_name () =
  match Tool_metrics_store.read_series ~masc_root ~window ?tool_name () with
  | Ok series -> series
  | Error error -> Alcotest.failf "read_series: %s" error
;;

let test_read_series_groups_the_stored_calls () =
  with_masc_root (fun ~masc_root ->
    let insert = insert_exn ~masc_root in
    insert ~record_id:"r1" ~ts:(utc_midnight +. 10.0) ~tool_name:"read" ~disposition:"completed" 100.0;
    insert ~record_id:"r2" ~ts:(utc_midnight +. 20.0) ~tool_name:"read" ~disposition:"failed" 300.0;
    insert ~record_id:"r3" ~ts:(utc_midnight +. hour +. 5.0) ~tool_name:"write" ~disposition:"completed" 50.0;
    (* Before the window and at its end: both are outside. *)
    insert ~record_id:"r4" ~ts:(utc_midnight -. 1.0) ~tool_name:"read" ~disposition:"completed" 1.0;
    insert ~record_id:"r5" ~ts:(utc_midnight +. (2.0 *. hour)) ~tool_name:"read" ~disposition:"completed" 1.0;
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. (2.0 *. hour)) ~width:S.Hour ~offset:0
    in
    let all = read_series_exn ~masc_root ~window () in
    Alcotest.(check (list int)) "calls per hour" [ 2; 1 ] (calls all);
    Alcotest.(check int) "failed calls" 1 all.total.failure_count;
    Alcotest.(check (list string))
      "tools by time spent"
      [ "read"; "write" ]
      (List.map (fun (tool : S.tool_usage) -> tool.name) all.top_by_time);
    let only_write = read_series_exn ~masc_root ~window ~tool_name:"write" () in
    Alcotest.(check (list int)) "calls of one tool" [ 0; 1 ] (calls only_write))
;;

let test_read_series_counts_the_stored_long_calls () =
  with_masc_root (fun ~masc_root ->
    let insert = insert_exn ~masc_root in
    insert ~record_id:"short" ~ts:(utc_midnight +. 10.0) ~tool_name:"Execute" ~disposition:"completed" (minute_ms -. 1.0);
    insert ~record_id:"long" ~ts:(utc_midnight +. 20.0) ~tool_name:"Execute" ~disposition:"completed" minute_ms;
    insert
      ~record_id:"long-failed"
      ~ts:(utc_midnight +. hour +. 5.0)
      ~tool_name:"Execute"
      ~disposition:"failed"
      (10.0 *. minute_ms);
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. (2.0 *. hour)) ~width:S.Hour ~offset:0
    in
    let series = read_series_exn ~masc_root ~window () in
    Alcotest.(check (list int)) "long calls per hour" [ 1; 1 ] (long_counts series);
    Alcotest.(check (float 0.0)) "time inside the long calls" (11.0 *. minute_ms) series.total.long_total_ms)
;;

(* A row written before sizes were kept, as the live database holds 800,000 of:
   an event without a row in the size table. *)
let insert_unsized_row_exn ~masc_root ~record_id ~ts ~tool_name duration_ms =
  let db = Sqlite3.db_open (Tool_metrics_store.database_path ~masc_root) in
  let sql =
    Printf.sprintf
      "INSERT INTO tool_metric_events (record_id, ts, tool_name, disposition, duration_ms) \
       VALUES ('%s', %f, '%s', 'completed', %f)"
      record_id
      ts
      tool_name
      duration_ms
  in
  let rc = Sqlite3.exec db sql in
  let closed = Sqlite3.db_close db in
  if not (Sqlite3.Rc.is_success rc && closed)
  then Alcotest.failf "insert unsized row: %s" (Sqlite3.Rc.to_string rc)
;;

let test_read_series_sums_stored_sizes_and_leaves_old_rows_unsized () =
  with_masc_root (fun ~masc_root ->
    insert_exn ~result_bytes:1000 ~masc_root ~record_id:"read-1" ~ts:(utc_midnight +. 10.0) ~tool_name:"read" ~disposition:"completed" 5.0;
    insert_exn ~result_bytes:50 ~masc_root ~record_id:"write-1" ~ts:(utc_midnight +. 20.0) ~tool_name:"write" ~disposition:"completed" 5.0;
    insert_unsized_row_exn ~masc_root ~record_id:"read-old" ~ts:(utc_midnight +. 30.0) ~tool_name:"read" 5.0;
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let all = read_series_exn ~masc_root ~window () in
    Alcotest.(check int) "all three calls are counted" 3 all.total.call_count;
    Alcotest.(check int) "two calls have a size" 2 all.total.result_observed_count;
    Alcotest.(check int) "bytes of the sized calls" 1050 all.total.result_bytes_total;
    Alcotest.(check (option int)) "largest result" (Some 1000) all.total.result_bytes_max;
    let only_read = read_series_exn ~masc_root ~window ~tool_name:"read" () in
    Alcotest.(check int) "read: both calls" 2 only_read.total.call_count;
    Alcotest.(check int) "read: one call has a size" 1 only_read.total.result_observed_count;
    Alcotest.(check int) "read: bytes" 1000 only_read.total.result_bytes_total)
;;

let test_insert_keeps_the_first_size_of_a_record_id () =
  with_masc_root (fun ~masc_root ->
    let insert result_bytes =
      insert_exn ~result_bytes ~masc_root ~record_id:"same" ~ts:(utc_midnight +. 10.0) ~tool_name:"read" ~disposition:"completed" 5.0
    in
    insert 7;
    insert 99;
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let series = read_series_exn ~masc_root ~window () in
    Alcotest.(check int) "one call" 1 series.total.call_count;
    Alcotest.(check int) "the first size stays" 7 series.total.result_bytes_total)
;;

let test_read_series_counts_stored_callers () =
  with_masc_root (fun ~masc_root ->
    let insert = insert_exn ~masc_root in
    insert ~caller:"keeper-a" ~record_id:"a1" ~ts:(utc_midnight +. 1.0) ~tool_name:"Execute" ~disposition:"completed" 1.0;
    insert ~caller:"keeper-a" ~record_id:"a2" ~ts:(utc_midnight +. 2.0) ~tool_name:"Read" ~disposition:"failed" 1.0;
    insert ~caller:"keeper-b" ~record_id:"b1" ~ts:(utc_midnight +. 3.0) ~tool_name:"Execute" ~disposition:"completed" 1.0;
    (* A call made outside any Keeper, or stored before callers were kept. *)
    insert ~record_id:"old" ~ts:(utc_midnight +. 4.0) ~tool_name:"Execute" ~disposition:"completed" 1.0;
    insert ~caller:" \t" ~record_id:"blank" ~ts:(utc_midnight +. 5.0)
      ~tool_name:"Execute" ~disposition:"completed" 1.0;
    let recent = Result.get_ok
      (Tool_metrics_store.read_recent_with_caller ~masc_root ~n:1 ()) in
    Alcotest.(check bool) "blank caller is unobserved in recent calls" true
      (match recent with [({record_id = "blank"; _}, None)] -> true | _ -> false);
    (* A record id stored twice keeps its first caller. *)
    insert ~caller:"keeper-b" ~record_id:"a1" ~ts:(utc_midnight +. 1.0) ~tool_name:"Execute" ~disposition:"completed" 1.0;
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let callers (series : S.t) =
      List.map (fun (row : S.caller_usage) -> row.caller, row.usage.call_count) series.by_caller
    in
    let all = read_series_exn ~masc_root ~window () in
    Alcotest.(check (list (pair string int)))
      "each Keeper's calls"
      [ "keeper-a", 2; "keeper-b", 1 ]
      (callers all);
    Alcotest.(check int) "absent and blank callers" 2 all.caller_unobserved_count;
    let executes = read_series_exn ~masc_root ~window ~tool_name:"Execute" () in
    Alcotest.(check (list (pair string int)))
      "a tool filter narrows the Keepers to the calls of that tool"
      [ "keeper-a", 1; "keeper-b", 1 ]
      (callers executes))
;;

let test_read_series_counts_stored_failure_classes () =
  with_masc_root (fun ~masc_root ->
    let insert = insert_exn ~masc_root in
    insert ~record_id:"ok" ~ts:(utc_midnight +. 1.0) ~tool_name:"Execute" ~disposition:"completed" 1.0;
    insert
      ~failure_class:Tool_result.Dependency_unavailable
      ~record_id:"dep"
      ~ts:(utc_midnight +. 2.0)
      ~tool_name:"Execute"
      ~disposition:"failed"
      1.0;
    insert
      ~failure_class:Tool_result.Policy_rejection
      ~record_id:"policy"
      ~ts:(utc_midnight +. 3.0)
      ~tool_name:"Read"
      ~disposition:"failed"
      1.0;
    (* A failure stored without a class, as every failure was before classes. *)
    insert ~record_id:"old" ~ts:(utc_midnight +. 4.0) ~tool_name:"Read" ~disposition:"failed" 1.0;
    (* A record id stored twice keeps its first class. *)
    insert
      ~failure_class:Tool_result.Runtime_failure
      ~record_id:"dep"
      ~ts:(utc_midnight +. 2.0)
      ~tool_name:"Execute"
      ~disposition:"failed"
      1.0;
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let all = read_series_exn ~masc_root ~window () in
    Alcotest.(check (list int))
      "failures, dependency, policy, runtime, unclassified"
      [ 3; 1; 1; 0; 1 ]
      [ all.total.failure_count
      ; all.total.failure_classes.dependency_unavailable
      ; all.total.failure_classes.policy_rejection
      ; all.total.failure_classes.runtime_failure
      ; all.total.failure_unclassified_count
      ];
    let only_read = read_series_exn ~masc_root ~window ~tool_name:"Read" () in
    Alcotest.(check (list int))
      "one tool: policy and unclassified"
      [ 1; 1 ]
      [ only_read.total.failure_classes.policy_rejection; only_read.total.failure_unclassified_count ])
;;

let test_insert_refuses_a_negative_size () =
  with_masc_root (fun ~masc_root ->
    match
      Tool_metrics_store.insert
        ~masc_root
        ~result_bytes:(-1)
        ~failure_class:None
        { Tool_metrics_store.record_id = "negative"
        ; ts = utc_midnight
        ; tool_name = "read"
        ; disposition = "completed"
        ; duration_ms = 1.0
        }
    with
    | Error _ -> ()
    | Ok () -> Alcotest.fail "a negative size was stored")
;;

let test_read_series_without_a_database_is_empty_and_creates_none () =
  with_masc_root (fun ~masc_root ->
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let series = read_series_exn ~masc_root ~window () in
    Alcotest.(check int) "no calls" 0 series.total.call_count;
    Alcotest.(check bool)
      "reading did not create the database"
      false
      (Sys.file_exists (Tool_metrics_store.database_path ~masc_root)))
;;

let test_unreadable_store_is_not_an_empty_window () =
  with_masc_root (fun ~masc_root ->
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let require_error label result =
      match result with
      | Error _ -> ()
      | Ok _ -> Alcotest.failf "%s hid the path failure" label
    in
    let check_broken () =
      let module Store = Tool_metrics_store in
      require_error "series" (Store.read_series ~masc_root ~window ());
      require_error "recent" (Store.read_recent ~masc_root ~n:1 ())
    in
    (* Prime an absent-store cache entry before the path becomes invalid. *)
    ignore (read_series_exn ~masc_root ~window ());
    Out_channel.with_open_bin masc_root (fun _ -> ());
    check_broken ();
    Sys.remove masc_root;
    let dangling path =
      Unix.symlink (path ^ ".missing") path;
      Fun.protect ~finally:(fun () -> Unix.unlink path) check_broken
    in
    dangling masc_root;
    Unix.mkdir masc_root 0o700;
    let path = Tool_metrics_store.database_path ~masc_root in
    dangling path;
    Unix.mkdir path 0o700;
    check_broken ();
    Unix.rmdir path;
    insert_exn ~masc_root ~record_id:"after-repair" ~ts:utc_midnight
      ~tool_name:"read" ~disposition:"completed" 10.;
    let series = read_series_exn ~masc_root ~window () in
    Alcotest.(check int) "the repaired store is observed" 1 series.total.call_count;
    (* Read access may survive chmod for a privileged test runner. *)
    let original = (Unix.stat path).st_perm in
    Fun.protect ~finally:(fun () -> Unix.chmod path original) (fun () ->
      Unix.chmod path 0;
      match Unix.access path [ Unix.R_OK ] with
      | () -> ()
      | exception Unix.Unix_error (Unix.EACCES, _, _) -> check_broken ()))
;;

let test_store_follows_workspace_selection () =
  with_masc_root (fun ~masc_root ->
    let module Store = Tool_metrics_store in
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let a = masc_root ^ "-a" and b = masc_root ^ "-b" in
    let insert masc_root record_id =
      insert_exn ~masc_root ~record_id ~ts:utc_midnight
        ~tool_name:record_id ~disposition:"completed" 1.
    in
    let get = function Ok x -> x | Error e -> Alcotest.fail e in
    let check_reads path expected =
      let observed = Store.read_recent ~masc_root:path ~n:10 () |> get in
      Alcotest.(check (list string)) "recent rows belong to the selected database"
        expected (List.map (fun (row : Store.row) -> row.record_id) observed
                  |> List.sort String.compare);
      let series = read_series_exn ~masc_root:path ~window () in
      Alcotest.(check int) "series uses the same file" (List.length expected) series.total.call_count
    in
    insert a "first";
    insert b "second";
    insert b "third";
    (* Switch the workspace link only. Both database files and all their
       sidecars stay in place, including while connections are open. *)
    Unix.symlink a masc_root;
    Fun.protect ~finally:(fun () -> Unix.unlink masc_root) (fun () ->
      check_reads masc_root [ "first" ];
      let select target =
        let next = masc_root ^ "-next" in
        Unix.symlink target next;
        Unix.rename next masc_root
      in
      select b;
      let switched = read_series_exn ~masc_root ~window () in
      Alcotest.(check int) "warm series follows first" 2 switched.total.call_count;
      check_reads masc_root [ "second"; "third" ];
      select a;
      check_reads masc_root [ "first" ];
      select b;
      insert masc_root "fourth";
      check_reads masc_root [ "fourth"; "second"; "third" ];
      check_reads a [ "first" ];
      check_reads b [ "fourth"; "second"; "third" ]))
;;

let test_cache_rechecks_workspace_selection () =
  with_masc_root (fun ~masc_root ->
    let a = masc_root ^ "-a" and b = masc_root ^ "-b" in
    let insert masc_root record_id =
      insert_exn ~masc_root ~record_id ~ts:utc_midnight
        ~tool_name:"read" ~disposition:"completed" 1.
    in
    insert a "first";
    insert b "second";
    let path = Tool_metrics_store.database_path ~masc_root in
    let select target =
      let next = masc_root ^ "-next" in
      Unix.symlink target next;
      Unix.rename next masc_root
    in
    let cache =
      Sqlite_read_cache.create ~storage:(Sqlite_file.Owned Wal)
        ~capacity:2 ~max_idle_per_path:1 ~configure:ignore
    in
    let read ?(valid = Fun.const true) ?(after_load = Fun.id) () =
      let load ~file:_ db =
        let value = ref None in
        let cb row = value := Some row.(0) in
        let rc = Sqlite3.exec_not_null_no_headers db ~cb "SELECT record_id FROM tool_metric_events" in
        if not (Sqlite3.Rc.is_success rc) then Alcotest.fail (Sqlite3.Rc.to_string rc);
        after_load ();
        Ok (Option.get !value)
      in
      Sqlite_read_cache.read cache ~path ~follow:true ~present:(Fun.const true)
        ~key:() ~valid ~cacheable:(Fun.const true) ~error:Fun.id ~load
    in
    select a;
    Fun.protect ~finally:(fun () -> Sqlite_read_cache.clear cache; Unix.unlink masc_root)
      (fun () ->
        Alcotest.(check bool) "first selection" true (read () = Ok (Some "first"));
        let hit = read ~valid:(fun _ -> select b; true) () in
        Alcotest.(check bool) "a changed hit is rejected" true (Result.is_error hit);
        let fresh = read ~after_load:(fun () -> select a) () in
        Alcotest.(check bool) "a changed new result is rejected" true (Result.is_error fresh);
        Alcotest.(check bool) "reader recovers after changes" true (read () = Ok (Some "first"))))
;;

let sliding_exn ~span_s ~until ~width ~offset =
  match S.sliding_window ~span_s ~until ~width ~utc_offset_min:offset with
  | Ok window -> window
  | Error error -> Alcotest.failf "sliding window: %s" error
;;

let test_empty_window_deadline_changes_real_bucket_labels () =
  List.iter (fun (width, span_s, offset, origin) ->
    let until = origin +. (span_s /. 2.0) in
    let make until = sliding_exn ~span_s ~until ~width ~offset in
    let window = make until in
    let deadline = S.next_change_at window ~oldest_sample:None ~next_sample:None in
    let initial = series_of window [] in
    let before = series_of (make (Float.pred deadline)) [] in
    let after = series_of (make deadline) [] in
    Alcotest.(check bool) "quiet deadline is in the future" true (deadline > until);
    Alcotest.(check (list (float 0.0))) "no earlier bucket-label change"
      (starts initial) (starts before);
    Alcotest.(check bool) "empty payload bucket labels actually change" true
      (starts initial <> starts after))
    [S.Hour, hour, 0, utc_midnight; S.Day, day, seoul_offset_min, seoul_midnight]
;;

let test_row_expiry_respects_inclusive_lower_bound () =
  let until = utc_midnight +. 1800.0 in
  let ts = until -. hour +. 10.0 in
  let make until = sliding_exn ~span_s:hour ~until ~width:S.Hour ~offset:0 in
  let deadline = S.next_change_at (make until) ~oldest_sample:(Some ts) ~next_sample:None in
  let since_before, _ = S.window_bounds (make (Float.pred deadline)) in
  let since_after, _ = S.window_bounds (make deadline) in
  Alcotest.(check bool) "row still included just before expiry" true (since_before <= ts);
  Alcotest.(check bool) "first expiry passes row timestamp" true (since_after > ts)
;;

let test_snapshot_deadlines_follow_actual_filtered_rows () =
  with_masc_root (fun ~masc_root ->
    let now = utc_midnight +. 1800.0 in
    let old_ts = now -. hour +. 10.0 in
    let future_ts = now +. 7.0 in
    insert_exn ~masc_root ~record_id:"selected-old" ~ts:old_ts ~tool_name:"read"
      ~disposition:"completed" 1.0;
    insert_exn ~masc_root ~record_id:"selected-future" ~ts:future_ts ~tool_name:"read"
      ~disposition:"failed" 2.0;
    insert_exn ~masc_root ~record_id:"other-tool" ~ts:(now +. 1.0) ~tool_name:"write"
      ~disposition:"completed" 3.0;
    let observe until =
      let window = sliding_exn ~span_s:hour ~until ~width:S.Hour ~offset:0 in
      match Tool_metrics_store.observe_series ~masc_root ~window ~tool_name:"read" () with
      | Ok observation -> observation
      | Error error -> Alcotest.failf "observe series: %s" error in
    let initial = observe now in
    Alcotest.(check int) "only admitted selected row" 1 initial.series.total.call_count;
    Alcotest.(check (float 0.0)) "unrelated future row creates no deadline"
      (Float.succ future_ts) initial.next_change_at;
    let admitted = observe initial.next_change_at in
    Alcotest.(check int) "future row enters without a write" 2 admitted.series.total.call_count;
    let before_expiry = observe (Float.pred admitted.next_change_at) in
    Alcotest.(check int) "inclusive cutoff retains row" 2 before_expiry.series.total.call_count;
    let expired = observe admitted.next_change_at in
    Alcotest.(check int) "oldest row expires without a write" 1 expired.series.total.call_count;
    Alcotest.(check int) "remaining failure retained" 1 expired.series.total.failure_count)
;;

let test_missing_store_observation_has_only_bucket_deadline () =
  with_masc_root (fun ~masc_root ->
    let until = utc_midnight +. 1800.0 in
    let window = sliding_exn ~span_s:hour ~until ~width:S.Hour ~offset:0 in
    match Tool_metrics_store.observe_series ~masc_root ~window () with
    | Error error -> Alcotest.failf "missing store: %s" error
    | Ok observed ->
        Alcotest.(check int) "missing store has no samples" 0 observed.series.total.call_count;
        Alcotest.(check (float 0.0)) "only actual bucket-label deadline"
          (S.next_change_at window ~oldest_sample:None ~next_sample:None) observed.next_change_at;
        Alcotest.(check bool) "observation creates no database" false
          (Sys.file_exists (Tool_metrics_store.database_path ~masc_root)))
;;

let test_overflow_rejects_only_the_affected_observation () =
  with_masc_root (fun ~masc_root ->
    let add record_id tool_name ts =
      insert_exn ~masc_root ~record_id ~ts ~tool_name ~disposition:"completed"
        Float.max_float
    in
    let window = window_exn ~since:utc_midnight ~until:(utc_midnight +. hour)
        ~width:S.Hour ~offset:0 in
    let read ?tool_name () = Tool_metrics_store.read_series ~masc_root ~window ?tool_name () in
    add "first" "a" utc_midnight;
    Alcotest.(check bool) "one measurement is readable" true (Result.is_ok (read ()));
    add "second" "b" (utc_midnight +. 1.);
    Alcotest.(check bool) "cannot publish a nonfinite duration" true (Result.is_error (read ()));
    List.iter (fun tool_name ->
      let series = Result.get_ok (read ~tool_name ()) in
      Alcotest.(check int) "filtered view is not poisoned" 1 series.total.call_count;
      Alcotest.(check bool) "exact duration preserved" true
        (Float.equal series.total.total_ms Float.max_float))
      ["a"; "b"])
;;

let test_read_series_caches_within_deadline_and_invalidates_on_insert () =
  with_masc_root (fun ~masc_root ->
    let now = utc_midnight +. 1800.0 in
    insert_exn ~masc_root ~record_id:"cache-1" ~ts:(now -. 60.0) ~tool_name:"read"
      ~disposition:"completed" 5.0;
    let w1 = sliding_exn ~span_s:hour ~until:now ~width:S.Hour ~offset:0 in
    let w2 = sliding_exn ~span_s:hour ~until:(now +. 1.0) ~width:S.Hour ~offset:0 in
    let s1 =
      match Tool_metrics_store.read_series ~masc_root ~window:w1 () with
      | Ok s -> s
      | Error err -> Alcotest.failf "read_series w1: %s" err
    in
    let s2 =
      match Tool_metrics_store.read_series ~masc_root ~window:w2 () with
      | Ok s -> s
      | Error err -> Alcotest.failf "read_series w2: %s" err
    in
    Alcotest.(check int) "initial call count" 1 s1.total.call_count;
    Alcotest.(check bool) "advancing window within deadline reuses cached buckets" true
      (s1.buckets == s2.buckets);
    Alcotest.(check (float 0.0)) "cached series updates window until bound" (now +. 1.0)
      (snd (S.window_bounds s2.window));
    insert_exn ~masc_root ~record_id:"cache-2" ~ts:(now +. 0.5) ~tool_name:"read"
      ~disposition:"completed" 7.0;
    let s3 =
      match Tool_metrics_store.read_series ~masc_root ~window:w2 () with
      | Ok s -> s
      | Error err -> Alcotest.failf "read_series after insert: %s" err
    in
    Alcotest.(check int) "insert invalidates series cache immediately" 2 s3.total.call_count)
;;

(* POSIX file locks are process-scoped. Exercise another process, not
   just a second SQLite connection using this process's own lock table. *)
let writer_arg = "--try-tool-metrics-writer"

let try_writer path =
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  let status =
    let rc = Sqlite3.exec db "BEGIN IMMEDIATE" in
    if rc = Sqlite3.Rc.BUSY then 0
    else if rc = Sqlite3.Rc.OK then (
      ignore (Sqlite3.exec db "ROLLBACK" : Sqlite3.Rc.t);
      1)
    else failwith (Sqlite3.Rc.to_string rc)
  in
  if not (Sqlite3.db_close db) then failwith "close child";
  exit status
;;

let check_writer_exclusion path label =
  let argv = [| Sys.executable_name; writer_arg; path |] in
  let pid = Unix.create_process Sys.executable_name argv Unix.stdin Unix.stdout Unix.stderr in
  let rec wait () =
    match Unix.waitpid [] pid with
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
    | _, Unix.WEXITED 0 -> ()
    | _, Unix.WEXITED 1 -> Alcotest.failf "%s admitted a second writer" label
    | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) ->
      Alcotest.failf "%s writer process failed" label
  in
  wait ()
;;

let test_series_preserves_writer_exclusion () =
  with_masc_root (fun ~masc_root ->
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    insert_exn ~masc_root ~record_id:"locked" ~ts:utc_midnight ~tool_name:"read"
      ~disposition:"completed" 1.;
    let path = Tool_metrics_store.database_path ~masc_root in
    let writer = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () ->
      ignore (Sqlite3.exec writer "ROLLBACK" : Sqlite3.Rc.t);
      ignore (Sqlite3.db_close writer : bool)) (fun () ->
      let rc = Sqlite3.exec writer "BEGIN IMMEDIATE" in
      if not (Sqlite3.Rc.is_success rc) then Alcotest.fail (Sqlite3.Rc.to_string rc);
      check_writer_exclusion path "writer transaction";
      ignore (read_series_exn ~masc_root ~window ());
      ignore (read_series_exn ~masc_root ~window ());
      check_writer_exclusion path "reading a series during the transaction"))
;;

let test_series_observes_independent_commits () =
  with_masc_root (fun ~masc_root ->
    let window =
      window_exn ~since:utc_midnight ~until:(utc_midnight +. hour) ~width:S.Hour ~offset:0
    in
    let read () = read_series_exn ~masc_root ~window () in
    insert_exn ~masc_root ~record_id:"initial" ~ts:utc_midnight ~tool_name:"read"
      ~disposition:"completed" 1.;
    let first = read () in
    insert_unsized_row_exn ~masc_root ~record_id:"other" ~ts:utc_midnight ~tool_name:"read" 7.;
    let updated = read () in
    Alcotest.(check int) "one original row" 1 first.total.call_count;
    Alcotest.(check int) "independent write becomes visible" 2 updated.total.call_count;
    Alcotest.(check bool) "updated buckets can be reused" true (updated.buckets == (read ()).buckets))
;;

let exec_exn ~masc_root sql =
  let db = Sqlite3.db_open (Tool_metrics_store.database_path ~masc_root) in
  let rc = Sqlite3.exec db sql in
  if not (Sqlite3.db_close db && Sqlite3.Rc.is_success rc)
  then Alcotest.failf "%s: %s" sql (Sqlite3.Rc.to_string rc)
;;

(* A read takes only the rows added since the last one. It must still answer
   what the table holds after a window that starts earlier, a deletion by age,
   and a deleted last row whose rowid SQLite gives to the next one. *)
let test_series_follows_the_table_between_reads () =
  with_masc_root (fun ~masc_root ->
    let at hours = utc_midnight +. (hours *. hour) in
    let insert record_id ts =
      insert_exn ~masc_root ~record_id ~ts ~tool_name:record_id ~disposition:"completed" 1.
    in
    let tools since =
      let window = window_exn ~since:(at since) ~until:(at 12.) ~width:S.Hour ~offset:0 in
      (read_series_exn ~masc_root ~window ()).top_by_time
      |> List.map (fun (tool : S.tool_usage) -> tool.name)
      |> List.sort String.compare
    in
    let check label expected since = Alcotest.(check (list string)) label expected (tools since) in
    insert "a" (at 1.);
    insert "b" (at 5.);
    check "a short window" [ "b" ] 4.;
    check "an earlier start reads the older rows" [ "a"; "b" ] 0.;
    insert "c" (at 6.);
    insert "late" (at 2.);
    check "added rows, one of them old" [ "a"; "b"; "c"; "late" ] 0.;
    exec_exn ~masc_root (Printf.sprintf "DELETE FROM tool_metric_events WHERE ts < %f" (at 1.5));
    check "a row deleted by age" [ "b"; "c"; "late" ] 0.;
    exec_exn ~masc_root "DELETE FROM tool_metric_events WHERE record_id = 'late'";
    insert "d" (at 7.);
    check "a new row under the last row's id" [ "b"; "c"; "d" ] 0.;
    exec_exn ~masc_root "DELETE FROM tool_metric_events";
    check "an emptied table" [] 0.;
    insert "e" (at 7.);
    check "the first row after it" [ "e" ] 0.;
    insert "f" (at 1.);
    insert "g" (at 7.5);
    check "an old row and a new one" [ "e"; "f"; "g" ] 0.;
    exec_exn ~masc_root (Printf.sprintf "DELETE FROM tool_metric_events WHERE ts < %f" (at 2.));
    insert "older" (at 0.5);
    check "a deletion nobody read before an older row came" [ "e"; "g"; "older" ] 0.;
    insert "h" (at 8.);
    check "a short window in the next hour" [ "e"; "g"; "h" ] 4.;
    insert "i" (at 9.);
    check "and in the hour after it" [ "e"; "g"; "h"; "i" ] 4.;
    check "an earlier start once its hours were dropped" [ "e"; "g"; "h"; "i"; "older" ] 0.)
;;

(* A server that went back to an older version can find a failure class it does
   not know. Only the reads that select that call may fail, and they must. *)
let test_an_unreadable_row_fails_only_the_reads_that_select_it () =
  with_masc_root (fun ~masc_root ->
    let now = utc_midnight +. (48. *. hour) in
    let ago hours = now -. (hours *. hour) in
    let insert ?(tool_name = "other") record_id ts =
      insert_exn ~masc_root ~record_id ~ts ~tool_name ~disposition:"failed" 1.
    in
    let read ?tool_name ~since ~until () =
      let window = window_exn ~since ~until ~width:S.Hour ~offset:0 in
      Tool_metrics_store.read_series ~masc_root ~window ?tool_name ()
    in
    let check_reads label ~recent =
      let counts name expected answer =
        match answer with
        | Ok (series : S.t) ->
          Alcotest.(check int) (label ^ ": " ^ name) expected series.total.call_count
        | Error error -> Alcotest.failf "%s: %s: %s" label name error
      in
      let fails name answer =
        match answer with
        | Ok (_ : S.t) -> Alcotest.failf "%s: %s left the row out" label name
        | Error error ->
          Alcotest.(check string)
            (label ^ ": " ^ name)
            "unknown persisted tool metric failure class: from_a_later_version"
            error
      in
      fails "every tool, last day" (read ~since:(ago 24.) ~until:now ());
      fails "its own tool, last day" (read ~tool_name:"broken" ~since:(ago 24.) ~until:now ());
      counts "another tool, last day" (1 + recent)
        (read ~tool_name:"other" ~since:(ago 24.) ~until:now ());
      counts "a window that ends before it" 1 (read ~since:(ago 30.) ~until:(ago 10.) ());
      counts "a window that starts after it" recent (read ~since:(ago 2.) ~until:now ())
    in
    insert "old" (ago 20.);
    insert "recent" (ago 1.);
    (match read ~since:(ago 30.) ~until:now () with
     | Ok series -> Alcotest.(check int) "before the row comes" 2 series.total.call_count
     | Error error -> Alcotest.failf "before the row comes: %s" error);
    insert ~tool_name:"broken" "broken" (ago 5.);
    exec_exn
      ~masc_root
      "INSERT INTO tool_metric_failure_classes (record_id, failure_class) \
       VALUES ('broken', 'from_a_later_version')";
    check_reads "added since the last read" ~recent:1;
    insert "added" (ago 0.5);
    check_reads "held from an earlier read" ~recent:2;
    Tool_metrics_store.reset_for_testing ();
    check_reads "found by a first read" ~recent:2;
    exec_exn ~masc_root (Printf.sprintf "DELETE FROM tool_metric_events WHERE ts < %f" (ago 4.));
    match read ~since:(ago 24.) ~until:now () with
    | Ok series -> Alcotest.(check int) "once the row is deleted by age" 2 series.total.call_count
    | Error error -> Alcotest.failf "once the row is deleted by age: %s" error)
;;

let () =
  if Array.length Sys.argv = 3 && String.equal Sys.argv.(1) writer_arg
  then try_writer Sys.argv.(2);
  Alcotest.run
    "Tool_metrics_series"
    [ ( "window"
      , [ Alcotest.test_case "rejects what it cannot chart" `Quick test_window_rejects_what_it_cannot_chart
        ; Alcotest.test_case "day buckets follow the viewer's clock" `Quick test_day_buckets_follow_the_viewers_clock
        ; Alcotest.test_case "hour buckets follow a half-hour offset" `Quick test_hour_buckets_follow_a_half_hour_offset
        ; Alcotest.test_case
            "buckets west of UTC start after UTC midnight"
            `Quick
            test_buckets_west_of_utc_start_after_utc_midnight
        ; Alcotest.test_case
            "a window that starts mid-bucket includes that bucket"
            `Quick
            test_a_window_that_starts_mid_bucket_includes_that_bucket
        ] )
    ; ( "series"
      , [ Alcotest.test_case "a bucket with no calls has no latency" `Quick test_a_bucket_with_no_calls_has_no_latency
        ; Alcotest.test_case
            "samples outside the window or with bad durations are refused"
            `Quick
            test_samples_outside_the_window_or_with_bad_durations_are_refused
        ; Alcotest.test_case "overflow leaves all statistics unchanged" `Quick
            test_overflow_does_not_mutate_the_builder
        ; Alcotest.test_case "store and projections share duration validation" `Quick
            test_store_and_projections_agree_on_durations
        ; Alcotest.test_case "store rollback scopes a duration overflow to its window" `Quick
            test_overflow_rejects_only_the_affected_observation
        ; Alcotest.test_case
            "failed and deferred calls are counted and timed"
            `Quick
            test_failed_and_deferred_calls_are_counted_and_timed
        ; Alcotest.test_case "a call of one minute is long" `Quick test_a_call_of_one_minute_is_long
        ; Alcotest.test_case
            "long calls are counted per bucket and per tool"
            `Quick
            test_long_calls_are_counted_per_bucket_and_per_tool
        ; Alcotest.test_case "percentiles match Tool_metrics" `Quick test_percentiles_match_tool_metrics
        ; Alcotest.test_case "extracted ranks and split at the integer boundary" `Quick
            test_extracted_tool_ranks
        ; Alcotest.test_case "measured samples and independent workspace" `Quick
            test_measurement_workspace
        ; Alcotest.test_case "duration selection agrees with sorting and preserves observations"
            `Quick test_duration_selection
        ; Alcotest.test_case "top tools are ordered by time spent" `Quick test_top_tools_are_ordered_by_time_spent
        ; Alcotest.test_case "names parse into closed types" `Quick test_names_parse_into_closed_types
        ; Alcotest.test_case
            "json carries null for a bucket with no calls"
            `Quick
            test_json_carries_null_for_a_bucket_with_no_calls
        ; Alcotest.test_case
            "json counts long calls in every row and names the line"
            `Quick
            test_json_counts_long_calls_in_every_row_and_names_the_line
        ; Alcotest.test_case
            "result sizes are summed where they are known"
            `Quick
            test_result_sizes_are_summed_where_they_are_known
        ; Alcotest.test_case "a negative result size is refused" `Quick test_a_negative_result_size_is_refused
        ; Alcotest.test_case
            "failures are counted by class and unclassified ones apart"
            `Quick
            test_failures_are_counted_by_class_and_unclassified_ones_apart
        ; Alcotest.test_case
            "callers are counted apart and calls without one are left out"
            `Quick
            test_callers_are_counted_apart_and_calls_without_one_are_left_out
        ; Alcotest.test_case "disjoint callers preserve observable totals" `Quick test_disjoint_callers
        ; Alcotest.test_case "disjoint totals reject overflow" `Quick test_disjoint_totals_are_checked
        ; Alcotest.test_case
            "by_caller keeps the limit without hiding calls"
            `Quick
            test_by_caller_keeps_the_limit_without_hiding_calls
        ; Alcotest.test_case
            "a class on a call that did not fail is refused"
            `Quick
            test_a_class_on_a_call_that_did_not_fail_is_refused
        ; Alcotest.test_case
            "json carries result sizes and null for unsized buckets"
            `Quick
            test_json_carries_result_sizes_and_null_for_unsized_buckets
        ] )
    ; ( "store"
      , [ Alcotest.test_case "read_series groups the stored calls" `Quick test_read_series_groups_the_stored_calls
        ; Alcotest.test_case "read_series counts the stored long calls" `Quick test_read_series_counts_the_stored_long_calls
        ; Alcotest.test_case
            "read_series sums stored sizes and leaves old rows unsized"
            `Quick
            test_read_series_sums_stored_sizes_and_leaves_old_rows_unsized
        ; Alcotest.test_case
            "insert keeps the first size of a record id"
            `Quick
            test_insert_keeps_the_first_size_of_a_record_id
        ; Alcotest.test_case
            "read_series counts stored failure classes"
            `Quick
            test_read_series_counts_stored_failure_classes
        ; Alcotest.test_case "read_series counts the stored callers" `Quick test_read_series_counts_stored_callers
        ; Alcotest.test_case "insert refuses a negative size" `Quick test_insert_refuses_a_negative_size
        ; Alcotest.test_case
            "read_series without a database is empty and creates none"
            `Quick
            test_read_series_without_a_database_is_empty_and_creates_none
        ; Alcotest.test_case "deadline follows actual filtered rows without new writes" `Quick
            test_snapshot_deadlines_follow_actual_filtered_rows
        ; Alcotest.test_case "a blocked store never returns an empty read" `Quick
            test_unreadable_store_is_not_an_empty_window
        ; Alcotest.test_case "all readers and writes follow the workspace selection" `Quick
            test_store_follows_workspace_selection
        ; Alcotest.test_case "a workspace switch rejects both stale hits and loads" `Quick
            test_cache_rechecks_workspace_selection
        ; Alcotest.test_case "missing store has only a bucket deadline" `Quick
            test_missing_store_observation_has_only_bucket_deadline
        ; Alcotest.test_case "series reads preserve writer exclusion" `Quick
            test_series_preserves_writer_exclusion
        ; Alcotest.test_case "series reads observe independent commits" `Quick
            test_series_observes_independent_commits
        ; Alcotest.test_case "read_series follows the table between reads" `Quick
            test_series_follows_the_table_between_reads
        ; Alcotest.test_case "an unreadable row fails only the reads that select it" `Quick
            test_an_unreadable_row_fails_only_the_reads_that_select_it
        ; Alcotest.test_case "read_series caches within deadline and invalidates on insert" `Quick
            test_read_series_caches_within_deadline_and_invalidates_on_insert
        ] )
    ; ( "quiet deadlines"
      , [ Alcotest.test_case "empty hour/day windows change emitted bucket labels" `Quick
            test_empty_window_deadline_changes_real_bucket_labels
        ; Alcotest.test_case "expiry preserves inclusive lower bound" `Quick
            test_row_expiry_respects_inclusive_lower_bound ] )
    ]
;;
