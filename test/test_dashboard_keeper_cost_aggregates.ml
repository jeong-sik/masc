open Alcotest

module Workspace = Masc.Workspace
module Keeper_types = Keeper_types
module Keeper_types_support = Masc.Keeper_types_support
module Keeper_metrics_record = Masc.Keeper_metrics_record
module Keeper_cost_view = Masc.Keeper_cost_view

(* The tests read the document [GET /api/v1/dashboard/keeper-costs] answers,
   so they check the JSON written from the typed value. *)
let keeper_cost_aggregates_json ~config ~keepers ~window_minutes ~now_ts =
  Keeper_cost_view.to_json
    (Dashboard_http_keeper_feeds.keeper_cost_aggregates ~config ~keepers
       ~window_minutes ~now_ts)

let test_counter = ref 0

let temp_dir prefix =
  incr test_counter;
  let path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s_%d_%d_%d"
         prefix (Unix.getpid ()) !test_counter
         (int_of_float (Unix.gettimeofday () *. 1000.0)))
  in
  (try Unix.mkdir path 0o755 with
   | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  path

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String name);
          ("trace_id", `String ("trace-" ^ name));
        ])
  with
  | Ok meta -> meta
  | Error err -> fail ("meta_of_json_fixture failed: " ^ err)

let append_metric config keeper_name fields =
  Dated_jsonl.append
    (Keeper_types_support.keeper_metrics_store config keeper_name)
    (`Assoc fields)

let keeper_item json =
  match Yojson.Safe.Util.(json |> member "keepers") with
  | `List [ item ] -> item
  | other ->
      fail
        ("expected exactly one keeper aggregate, got: "
         ^ Yojson.Safe.to_string other)

let int_field key json =
  match Yojson.Safe.Util.member key json with
  | `Int value -> value
  | other ->
      fail
        (Printf.sprintf "field %s is not int: %s"
           key (Yojson.Safe.to_string other))

(* Every turn row lands in exactly one of reported, unreported, unread, for
   cost and for tokens alike; a path that skips a tally shows up here. *)
let check_partition aggregate =
  let samples = int_field "sample_count" aggregate in
  List.iter
    (fun prefix ->
      check int (prefix ^ " readings partition the samples") samples
        (int_field (prefix ^ "_reported_samples") aggregate
        + int_field (prefix ^ "_unreported_samples") aggregate
        + int_field (prefix ^ "_unread_samples") aggregate))
    [ "cost"; "tokens" ]

let float_field key json =
  match Yojson.Safe.Util.member key json with
  | `Float value -> value
  | `Int value -> float_of_int value
  | other ->
      fail
        (Printf.sprintf "field %s is not float: %s"
           key (Yojson.Safe.to_string other))

let test_only_current_turn_rows_count_as_cost_samples () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let base_dir = temp_dir "keeper_cost_aggregates" in
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:None);
  let keeper_name = "cost-keeper" in
  let meta = make_meta keeper_name in
  let ts = Unix.gettimeofday () -. 1.0 in
  (* Retired versionless row: never decoded, regardless of its shape. *)
  append_metric config keeper_name
    [
      ("ts_unix", `Float ts);
      ("cost_usd", `Float 42.0);
      ("latency_ms", `Int 500);
      ("input_tokens", `Int 1000);
      ("output_tokens", `Int 1000);
      ("total_tokens", `Int 2000);
    ];
  append_metric config keeper_name
    (Keeper_metrics_record.fields Keeper_metrics_record.Heartbeat
    @ [
      ("ts_unix", `Float ts);
      ("channel", `String "heartbeat");
      ("cost_usd", `Float 13.0);
      ("latency_ms", `Int 300);
      ( "usage"
      , `Assoc
          [ "input_tokens", `Int 300
          ; "output_tokens", `Int 300
          ; "total_tokens", `Int 600
          ] )
    ]);
  append_metric config keeper_name
    (Keeper_metrics_record.fields Keeper_metrics_record.Turn
    @ [
      ("ts_unix", `Float ts);
      ("channel", `String "turn");
      ("cost_usd", `Float 0.25);
      ("latency_ms", `Int 100);
      ( "usage"
      , `Assoc
          [ "input_tokens", `Int 10
          ; "output_tokens", `Int 5
          ; "total_tokens", `Int 15
          ] )
    ]);
  append_metric config keeper_name
    (Keeper_metrics_record.fields Keeper_metrics_record.Turn
    @ [
      ("ts_unix", `Float ts);
      ("channel", `String "turn");
      ("cost_usd", `Float 0.25);
      ("latency_ms", `Int 100);
      ("usage",
       `Assoc
         [
           ("input_tokens", `Int 7);
           ("output_tokens", `Int 3);
           ("total_tokens", `Int 10);
         ]);
    ]);
  let aggregate =
    keeper_cost_aggregates_json
      ~config ~keepers:[ meta ] ~window_minutes:60 ~now_ts:(Unix.gettimeofday ())
    |> keeper_item
  in
  check int "only current turns counted" 2 (int_field "sample_count" aggregate);
  check_partition aggregate;
  check (float 0.0001) "total cost excludes retired rows and heartbeat" 0.5
    (float_field "total_cost_usd" aggregate);
  check int "input tokens include nested current schema" 17
    (int_field "total_input_tokens" aggregate);
  check int "output tokens include nested current schema" 8
    (int_field "total_output_tokens" aggregate);
  check int "total tokens include nested current schema" 25
    (int_field "total_tokens" aggregate);
  check (float 0.0001) "p50 latency excludes snapshots" 100.0
    (float_field "p50_latency_ms" aggregate);
  check (float 0.0001) "p95 latency excludes snapshots" 100.0
    (float_field "p95_latency_ms" aggregate);
  check int "every counted turn reported a cost" 2
    (int_field "cost_reported_samples" aggregate);
  check int "no counted turn left its cost out" 0
    (int_field "cost_unreported_samples" aggregate)

let turn_row ~ts ~cost ~latency_ms ~total_tokens =
  Keeper_metrics_record.fields Keeper_metrics_record.Turn
  @ [
    ("ts_unix", `Float ts);
    ("channel", `String "turn");
    ("cost_usd", cost);
    ("latency_ms", `Int latency_ms);
    ( "usage"
    , `Assoc
        [ "input_tokens", `Int (total_tokens / 2)
        ; "output_tokens", `Int (total_tokens - (total_tokens / 2))
        ; "total_tokens", `Int total_tokens
        ] );
  ]

let run_keeper_aggregate ~prefix ~keeper_name rows =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let base_dir = temp_dir prefix in
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:None);
  List.iter (append_metric config keeper_name) rows;
  keeper_cost_aggregates_json
    ~config ~keepers:[ make_meta keeper_name ] ~window_minutes:60
    ~now_ts:(Unix.gettimeofday ())
  |> keeper_item

(* Subscription runtimes write [cost_usd: null]. Those turns still count as
   samples and their tokens still add up, but their cost is not folded into
   the sum as $0: the aggregate sums the reported costs and says how many
   turns left theirs out. *)
let test_unreported_cost_is_counted_not_summed_as_zero () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_cost_mixed" ~keeper_name:"mixed-keeper"
      [
        turn_row ~ts ~cost:(`Float 0.25) ~latency_ms:100 ~total_tokens:10;
        turn_row ~ts ~cost:`Null ~latency_ms:200 ~total_tokens:1000;
        turn_row ~ts ~cost:`Null ~latency_ms:300 ~total_tokens:2000;
      ]
  in
  check int "all three turns are samples" 3 (int_field "sample_count" aggregate);
  check_partition aggregate;
  check int "one turn reported its cost" 1
    (int_field "cost_reported_samples" aggregate);
  check int "two turns did not report a cost" 2
    (int_field "cost_unreported_samples" aggregate);
  check (float 0.0001) "sum covers only the reported cost" 0.25
    (float_field "total_cost_usd" aggregate);
  check int "tokens of unreported-cost turns still add up" 3010
    (int_field "total_tokens" aggregate)

let test_all_unreported_cost_leaves_total_unknown () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_cost_unreported"
      ~keeper_name:"subscription-keeper"
      [
        turn_row ~ts ~cost:`Null ~latency_ms:200 ~total_tokens:1000;
        turn_row ~ts ~cost:`Null ~latency_ms:300 ~total_tokens:2000;
      ]
  in
  check_partition aggregate;
  check int "no turn reported a cost" 0
    (int_field "cost_reported_samples" aggregate);
  check int "both turns left their cost out" 2
    (int_field "cost_unreported_samples" aggregate);
  (match Yojson.Safe.Util.member "total_cost_usd" aggregate with
   | `Null -> ()
   | other ->
       fail
         ("total cost must stay unknown when no turn reported one, got: "
          ^ Yojson.Safe.to_string other));
  check int "tokens are still counted" 3000 (int_field "total_tokens" aggregate)

(* #38718: a turn row the window may hold but whose ts_unix or latency_ms
   has a shape the writer never produces was dropped without a count, so
   the sum beside it read as exact. It is counted apart now. A row whose
   time places it before the window start is outside it and counts nowhere,
   whatever its latency. *)
let test_unread_turn_rows_are_counted () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let before_window = ts -. 7200.0 in
  let with_field key value fields = (key, value) :: List.remove_assoc key fields in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_cost_unread_rows" ~keeper_name:"odd"
      [ turn_row ~ts ~cost:(`Float 0.25) ~latency_ms:100 ~total_tokens:10
      ; with_field "ts_unix" (`String "yesterday")
          (turn_row ~ts ~cost:(`Float 1.0) ~latency_ms:100 ~total_tokens:10)
      ; with_field "latency_ms" (`Float 1.5)
          (turn_row ~ts ~cost:(`Float 1.0) ~latency_ms:100 ~total_tokens:10)
      ; turn_row ~ts:before_window ~cost:(`Float 9.0) ~latency_ms:100
          ~total_tokens:10
      ; with_field "latency_ms" (`Float 1.5)
          (turn_row ~ts:before_window ~cost:(`Float 9.0) ~latency_ms:100
             ~total_tokens:10)
      ]
  in
  let read = Yojson.Safe.Util.member "metrics_read" aggregate in
  check int "an unplaceable row and an in-window row with no latency" 2
    (int_field "unread_turn_rows" read);
  check int "only the readable in-window turn is a sample" 1
    (int_field "sample_count" aggregate);
  check (float 0.0001) "the sum covers that turn only" 0.25
    (float_field "total_cost_usd" aggregate)

(* A row whose kind this build cannot read -- another schema, or no
   record_kind -- may have been a turn, so it is counted with the turn rows
   that did not read; a heartbeat is not a turn and counts nowhere. *)
let test_rows_of_an_unreadable_kind_are_counted () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let with_field key value fields = (key, value) :: List.remove_assoc key fields in
  let turn = turn_row ~ts ~cost:(`Float 0.25) ~latency_ms:100 ~total_tokens:10 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_cost_unread_kind" ~keeper_name:"kinds"
      [ turn
      ; with_field "schema" (`String "keeper.metrics.v0") turn
      ; List.remove_assoc "record_kind" turn
      ; Keeper_metrics_record.fields Keeper_metrics_record.Heartbeat
        @ [ ("ts_unix", `Float ts) ]
      ]
  in
  let read = Yojson.Safe.Util.member "metrics_read" aggregate in
  check int "another schema and no kind are counted" 2
    (int_field "unread_turn_rows" read);
  check int "the readable turn is the one sample" 1
    (int_field "sample_count" aggregate)

let row_with ~ts ~latency_ms ~cost ~usage =
  Keeper_metrics_record.fields Keeper_metrics_record.Turn
  @ [ ("ts_unix", `Float ts); ("channel", `String "turn"); ("latency_ms", `Int latency_ms) ]
  @ (match cost with
     | Some cost -> [ ("cost_usd", cost) ]
     | None -> [])
  @ [ ("usage", usage) ]

let reported_usage ~input ~output =
  `Assoc
    [ "input_tokens", `Int input
    ; "output_tokens", `Int output
    ; "total_tokens", `Int (input + output)
    ]

(* The writer puts [null] in all three token fields when the runtime reported
   no usage. *)
let unreported_usage =
  `Assoc
    [ "input_tokens", `Null; "output_tokens", `Null; "total_tokens", `Null ]

let null_field key json =
  match Yojson.Safe.Util.member key json with
  | `Null -> ()
  | other ->
      fail
        (Printf.sprintf "field %s must be null, got: %s"
           key (Yojson.Safe.to_string other))

(* #38106: a turn whose runtime reported no token usage is counted, not
   summed as 0 tokens. *)
let test_unreported_tokens_are_counted_not_summed_as_zero () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_tokens_mixed" ~keeper_name:"mixed-tokens"
      [
        row_with ~ts ~latency_ms:100 ~cost:(Some (`Float 0.25))
          ~usage:(reported_usage ~input:7 ~output:3);
        row_with ~ts ~latency_ms:200 ~cost:(Some `Null) ~usage:unreported_usage;
      ]
  in
  check int "both turns are samples" 2 (int_field "sample_count" aggregate);
  check_partition aggregate;
  check int "one turn reported tokens" 1
    (int_field "tokens_reported_samples" aggregate);
  check int "one turn did not report tokens" 1
    (int_field "tokens_unreported_samples" aggregate);
  check int "no token field was unreadable" 0
    (int_field "tokens_unread_samples" aggregate);
  check int "input sum covers only the reported turn" 7
    (int_field "total_input_tokens" aggregate);
  check int "output sum covers only the reported turn" 3
    (int_field "total_output_tokens" aggregate);
  check int "total sum covers only the reported turn" 10
    (int_field "total_tokens" aggregate)

let test_all_unreported_tokens_leave_totals_unknown () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_tokens_unreported"
      ~keeper_name:"no-usage-keeper"
      [
        row_with ~ts ~latency_ms:100 ~cost:(Some `Null) ~usage:unreported_usage;
        row_with ~ts ~latency_ms:200 ~cost:(Some `Null) ~usage:unreported_usage;
      ]
  in
  check_partition aggregate;
  check int "no turn reported tokens" 0
    (int_field "tokens_reported_samples" aggregate);
  check int "both turns left their tokens out" 2
    (int_field "tokens_unreported_samples" aggregate);
  null_field "total_input_tokens" aggregate;
  null_field "total_output_tokens" aggregate;
  null_field "total_tokens" aggregate

(* The row-kind check already keeps only turn rows, so a turn that took 0 ms
   and reported no cost is still a turn: its tokens and latency count. *)
let test_zero_latency_uncosted_turn_is_a_sample () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_zero_latency" ~keeper_name:"fast-keeper"
      [
        row_with ~ts ~latency_ms:0 ~cost:(Some `Null)
          ~usage:(reported_usage ~input:40 ~output:2);
      ]
  in
  check int "the turn is a sample" 1 (int_field "sample_count" aggregate);
  check_partition aggregate;
  check int "its cost is counted as unreported" 1
    (int_field "cost_unreported_samples" aggregate);
  check int "its tokens add up" 42 (int_field "total_tokens" aggregate);
  check (float 0.0001) "its latency is in the percentiles" 0.0
    (float_field "p50_latency_ms" aggregate)

(* An integer [cost_usd] is a reported value. A row without the key is kept:
   its cost is counted as unread, and its tokens still add up. *)
let test_int_cost_is_reported_and_missing_cost_is_unread () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_cost_shapes" ~keeper_name:"shape-keeper"
      [
        row_with ~ts ~latency_ms:100 ~cost:(Some (`Int 2))
          ~usage:(reported_usage ~input:1 ~output:1);
        row_with ~ts ~latency_ms:100 ~cost:None
          ~usage:(reported_usage ~input:5 ~output:5);
      ]
  in
  check int "both rows are samples" 2 (int_field "sample_count" aggregate);
  check_partition aggregate;
  check int "the integer cost is reported" 1
    (int_field "cost_reported_samples" aggregate);
  check int "the missing cost is unread" 1
    (int_field "cost_unread_samples" aggregate);
  check int "the missing cost is not an unreported cost" 0
    (int_field "cost_unreported_samples" aggregate);
  check (float 0.0001) "the integer cost is summed" 2.0
    (float_field "total_cost_usd" aggregate);
  check int "tokens of the row without a cost still add up" 12
    (int_field "total_tokens" aggregate)

(* A [usage] the writer never produces (here: tokens as strings) is unread,
   not summed as 0 and not reported as a runtime that gave no usage. *)
let test_unreadable_usage_is_unread () =
  let ts = Unix.gettimeofday () -. 1.0 in
  let aggregate =
    run_keeper_aggregate ~prefix:"keeper_tokens_unread" ~keeper_name:"odd-usage"
      [
        row_with ~ts ~latency_ms:100 ~cost:(Some (`Float 0.5))
          ~usage:
            (`Assoc
              [ "input_tokens", `String "7"
              ; "output_tokens", `String "3"
              ; "total_tokens", `String "10"
              ]);
      ]
  in
  check int "the row is a sample" 1 (int_field "sample_count" aggregate);
  check_partition aggregate;
  check int "its tokens are unread" 1 (int_field "tokens_unread_samples" aggregate);
  check int "its tokens are not unreported" 0
    (int_field "tokens_unreported_samples" aggregate);
  null_field "total_tokens" aggregate;
  check (float 0.0001) "its cost still adds up" 0.5
    (float_field "total_cost_usd" aggregate)

(* #38364: the window is read by day file, not as the last N lines. *)

let default_window_minutes = 24 * 60

(* Write [rows] straight into the day file their own [ts_unix] names, so a
   row can land in yesterday's file as the writer would have put it. *)
let write_dated_rows config keeper_name rows =
  let location = Keeper_types_support.keeper_store_location config keeper_name Metrics in
  let base_dir = Dated_jsonl.Store.dir location in
  List.iter
    (fun (ts, fields) ->
      let dated = Dated_jsonl.Store.dated_path location ~ts in
      let month_dir = Filename.concat base_dir dated.month_dir in
      let rec mkdir_p dir =
        if not (Sys.file_exists dir) then (
          mkdir_p (Filename.dirname dir);
          Unix.mkdir dir 0o755)
      in
      mkdir_p month_dir;
      let out = open_out_gen [ Open_append; Open_creat ] 0o644 dated.path in
      output_string out fields;
      output_char out '\n';
      close_out out)
    rows

let aggregate_of_workspace ?(now_ts = Unix.gettimeofday ()) ?(window_minutes = default_window_minutes) ~prefix ~keeper_name write =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let config = Workspace.default_config (temp_dir prefix) in
  ignore (Workspace.init config ~agent_name:None);
  write config;
  keeper_cost_aggregates_json
    ~config ~keepers:[ make_meta keeper_name ] ~window_minutes ~now_ts
  |> keeper_item

let metrics_read aggregate =
  match Yojson.Safe.Util.member "metrics_read" aggregate with
  | `Assoc _ as read -> read
  | other -> fail ("metrics_read is not an object: " ^ Yojson.Safe.to_string other)

let string_field key json =
  match Yojson.Safe.Util.member key json with
  | `String value -> value
  | other -> fail (Printf.sprintf "field %s is not a string: %s" key (Yojson.Safe.to_string other))

let turn_json ~ts ~tokens =
  Yojson.Safe.to_string
    (`Assoc (turn_row ~ts ~cost:(`Float 0.01) ~latency_ms:100 ~total_tokens:tokens))

(* 600 turns in the window: the old reader kept the last 500 lines and
   dropped the rest without saying so. *)
let test_a_busy_window_counts_every_turn () =
  let turns = 600 in
  let now = Unix.gettimeofday () in
  let aggregate =
    aggregate_of_workspace ~prefix:"keeper_cost_busy" ~keeper_name:"busy"
      (fun config ->
        write_dated_rows config "busy"
          (List.init turns (fun _ -> (now -. 1.0, turn_json ~ts:(now -. 1.0) ~tokens:10))))
  in
  check int "every turn in the window is a sample" turns (int_field "sample_count" aggregate);
  check int "every token adds up" (turns * 10) (int_field "total_tokens" aggregate);
  check string "the whole window was read" "read" (string_field "state" (metrics_read aggregate))

let seconds_per_day = 86_400.0

(* Noon UTC, so the window start is noon of the day before and every row
   below lands in the day file its timestamp names, whatever the clock. *)
let fixed_now = 1_789_992_000.0

let start_of_window now = now -. (float_of_int default_window_minutes *. 60.0)

let () =
  assert (Float.rem fixed_now seconds_per_day = seconds_per_day /. 2.0)

(* The window is [start, now]: a turn at exactly the start counts, one a
   millisecond before it does not. The start sits in yesterday's day file,
   which the reader must open. *)
let test_the_window_start_day_file_is_read () =
  let now = fixed_now in
  let start = start_of_window now in
  let before = start -. 0.001 and inside = start +. 60.0 in
  let aggregate =
    aggregate_of_workspace ~now_ts:now ~prefix:"keeper_cost_edge" ~keeper_name:"edge"
      (fun config ->
        write_dated_rows config "edge"
          [ (before, turn_json ~ts:before ~tokens:1)
          ; (start, turn_json ~ts:start ~tokens:1000)
          ; (inside, turn_json ~ts:inside ~tokens:10)
          ; (now -. 1.0, turn_json ~ts:(now -. 1.0) ~tokens:100)
          ])
  in
  check int "the start, the edge turn and today's turn count" 3
    (int_field "sample_count" aggregate);
  check int "the turn before the start does not" 1110 (int_field "total_tokens" aggregate)

(* An unknown kind in the start day's file is still outside a shorter
   window when its own time can place it. An unreadable time remains a
   possible in-window turn and must still be counted. *)
let test_unread_kind_respects_the_window_before_classification () =
  let now = fixed_now in
  let outside = now -. 7200.0 in
  let row ts = turn_row ~ts ~cost:(`Float 0.25) ~latency_ms:100 ~total_tokens:10 in
  let missing_kind = List.remove_assoc "record_kind" (row outside) in
  let unknown_schema =
    ("schema", `String "keeper.metrics.v0") :: List.remove_assoc "schema" (row outside)
  in
  let aggregate =
    aggregate_of_workspace ~now_ts:now ~window_minutes:60
      ~prefix:"keeper_cost_outside_unknown_kind" ~keeper_name:"outside-kind"
      (fun config ->
        write_dated_rows config "outside-kind"
          [ outside, Yojson.Safe.to_string (`Assoc missing_kind)
          ; outside, Yojson.Safe.to_string (`Assoc unknown_schema)
          ])
  in
  check int "readable times place both unknown kinds outside the window" 0
    (int_field "unread_turn_rows" (metrics_read aggregate));
  check int "no outside row is a sample" 0 (int_field "sample_count" aggregate);
  let unplaceable =
    ("ts_unix", `String "unreadable") :: List.remove_assoc "ts_unix" (row (now -. 1.0))
    |> List.remove_assoc "record_kind"
  in
  let uncertain =
    aggregate_of_workspace ~now_ts:now ~window_minutes:60
      ~prefix:"keeper_cost_unknown_kind_unknown_time" ~keeper_name:"uncertain-kind"
      (fun config ->
        write_dated_rows config "uncertain-kind"
          [ now -. 1.0, Yojson.Safe.to_string (`Assoc unplaceable) ])
  in
  check int "an unknown kind with unreadable time remains a possible turn" 1
    (int_field "unread_turn_rows" (metrics_read uncertain))
;;

(* A row that is not JSON may have been a turn; the count says the sums
   beside it are a floor. *)
let test_malformed_rows_are_counted () =
  let now = Unix.gettimeofday () in
  let aggregate =
    aggregate_of_workspace ~prefix:"keeper_cost_malformed" ~keeper_name:"torn"
      (fun config ->
        write_dated_rows config "torn"
          [ (now -. 1.0, turn_json ~ts:(now -. 1.0) ~tokens:10); (now -. 1.0, "{\"ts_unix\":") ])
  in
  let read = metrics_read aggregate in
  check string "the window was read" "read" (string_field "state" read);
  check int "the torn row is counted" 1 (int_field "malformed_rows" read);
  check int "the whole turn still counts" 1 (int_field "sample_count" aggregate)

(* A store that cannot be read says so, and its sums say nothing: they are
   not the fragment read before the failure. *)
let test_an_unreadable_store_is_a_failure () =
  let now = fixed_now in
  let today_starts = now -. Float.rem now seconds_per_day in
  let aggregate =
    aggregate_of_workspace ~now_ts:now ~prefix:"keeper_cost_unreadable"
      ~keeper_name:"broken" (fun config ->
        (* Yesterday's last second is inside the window and in a file that
           reads first and is fine; today's file fails after it. *)
        let yesterday = today_starts -. 1.0 in
        write_dated_rows config "broken" [ (yesterday, turn_json ~ts:yesterday ~tokens:10) ];
        let location =
          Keeper_types_support.keeper_store_location config "broken" Metrics
        in
        (* Today's file is a directory: a path the store cannot read. *)
        let dated = Dated_jsonl.Store.dated_path location ~ts:now in
        if not (Sys.file_exists (Filename.dirname dated.path)) then
          Unix.mkdir (Filename.dirname dated.path) 0o755;
        Unix.mkdir dated.path 0o755)
  in
  let read = metrics_read aggregate in
  check string "the read failed" "failed" (string_field "state" read);
  check bool "the failure says why" true (String.length (string_field "reason" read) > 0);
  check int "no fragment is counted" 0 (int_field "sample_count" aggregate);
  List.iter
    (fun key -> check int (key ^ " is empty") 0 (int_field key aggregate))
    [ "cost_reported_samples"; "cost_unreported_samples"; "cost_unread_samples"
    ; "tokens_reported_samples"; "tokens_unreported_samples"; "tokens_unread_samples"
    ];
  List.iter
    (fun key -> null_field key aggregate)
    [ "total_cost_usd"; "total_tokens"; "p50_latency_ms"; "p95_latency_ms" ]

module Feeds = Dashboard_http_keeper_feeds

let window_result = result int string

(* The route refuses a window outside [1, max] rather than clamping it or
   reading every day file the store has. *)
let test_window_bounds () =
  let max = Feeds.keeper_costs_max_window_minutes in
  check window_result "absent is the default" (Ok max) (Feeds.keeper_costs_window_of_query None);
  check window_result "one minute is the least" (Ok 1)
    (Feeds.keeper_costs_window_of_query (Some "1"));
  check window_result "the maximum is accepted" (Ok max)
    (Feeds.keeper_costs_window_of_query (Some (string_of_int max)));
  List.iter
    (fun raw ->
      match Feeds.keeper_costs_window_of_query (Some raw) with
      | Error _ -> ()
      | Ok minutes -> failf "window %S was accepted as %d" raw minutes)
    [ "0"; "-1"; string_of_int (max + 1); string_of_int max_int; "1e12"; "abc"; "" ]
  ;
  (* The reader GraphQL calls has an integer, not a query string, and refuses
     the same windows. *)
  check window_result "minutes: one is the least" (Ok 1) (Feeds.keeper_costs_window_of_minutes 1);
  check window_result "minutes: the maximum is accepted" (Ok max)
    (Feeds.keeper_costs_window_of_minutes max);
  List.iter
    (fun minutes ->
      match Feeds.keeper_costs_window_of_minutes minutes with
      | Error _ -> ()
      | Ok accepted -> failf "window %d was accepted as %d" minutes accepted)
    [ 0; -1; max + 1; max_int ]

(* Several reads of one workspace, as the server makes them. *)
let with_workspace prefix f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let config = Workspace.default_config (temp_dir prefix) in
  ignore (Workspace.init config ~agent_name:None);
  f config

let aggregate_at config ~keeper_name ~now_ts =
  keeper_cost_aggregates_json
    ~config ~keepers:[ make_meta keeper_name ] ~window_minutes:default_window_minutes ~now_ts
  |> keeper_item

let default_window_seconds = float_of_int default_window_minutes *. 60.0

let replace_once ~sub ~by text =
  let n = String.length sub in
  let rec find i =
    if i + n > String.length text then fail ("no " ^ sub ^ " in the day file")
    else if String.equal (String.sub text i n) sub then i
    else find (i + 1)
  in
  let at = find 0 in
  String.sub text 0 at ^ by ^ String.sub text (at + n) (String.length text - at - n)

(* The day files are kept between reads: a second read folds the rows a file
   gained, not the file again. A row rewritten in place, same length, while
   the file grows is outside the append-only contract, and shows which read
   ran: a second whole read would sum the rewrite. *)
let test_a_second_read_folds_only_the_rows_appended () =
  with_workspace "keeper_cost_kept" (fun config ->
    let now = fixed_now in
    let first = now -. 2.0 and second = now -. 1.0 in
    write_dated_rows config "kept" [ (first, turn_json ~ts:first ~tokens:10) ];
    check int "the first read takes the row" 10
      (int_field "total_tokens" (aggregate_at config ~keeper_name:"kept" ~now_ts:now));
    let location = Keeper_types_support.keeper_store_location config "kept" Metrics in
    let path = (Dated_jsonl.Store.dated_path location ~ts:first).path in
    let rewritten =
      replace_once ~sub:{|"total_tokens":10|} ~by:{|"total_tokens":90|}
        (In_channel.with_open_bin path In_channel.input_all)
    in
    Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o644 path (fun oc ->
      output_string oc rewritten);
    write_dated_rows config "kept" [ (second, turn_json ~ts:second ~tokens:5) ];
    let aggregate = aggregate_at config ~keeper_name:"kept" ~now_ts:now in
    check int "the second read adds only the appended row" 15 (int_field "total_tokens" aggregate);
    check int "both turns are samples" 2 (int_field "sample_count" aggregate))

(* With no new row the answer changes when a kept row leaves the window: at
   the first instant after its time plus the window, which is what the
   server sleeps until before it announces the change. *)
let test_the_next_change_is_when_a_kept_row_leaves () =
  with_workspace "keeper_cost_next_change" (fun config ->
    let now = fixed_now in
    let ts = now -. 60.0 in
    write_dated_rows config "leaving" [ (ts, turn_json ~ts ~tokens:10) ];
    ignore (aggregate_at config ~keeper_name:"leaving" ~now_ts:now);
    let leaves = Float.succ (ts +. default_window_seconds) in
    check (option (float 0.)) "the row is the next change" (Some leaves)
      (Dashboard_http_keeper_feeds.keeper_costs_next_change
         ~base_path:config.Workspace.base_path ~now);
    check int "the instant before, it counts" 1
      (int_field "sample_count"
         (aggregate_at config ~keeper_name:"leaving" ~now_ts:(ts +. default_window_seconds)));
    check int "from that instant, it does not" 0
      (int_field "sample_count" (aggregate_at config ~keeper_name:"leaving" ~now_ts:leaves));
    let today_starts = now -. Float.rem now seconds_per_day in
    check (option (float 0.)) "then its day file leaving is the next change"
      (Some (today_starts +. seconds_per_day +. default_window_seconds))
      (Dashboard_http_keeper_feeds.keeper_costs_next_change
         ~base_path:config.Workspace.base_path ~now:leaves))

(* A row no time places counts while its day file is in the window, and
   stops when that day leaves it. *)
let test_an_unplaced_row_leaves_with_its_day () =
  with_workspace "keeper_cost_unplaced" (fun config ->
    let now = fixed_now in
    write_dated_rows config "torn" [ (now, "{\"ts_unix\":") ];
    let read now_ts = metrics_read (aggregate_at config ~keeper_name:"torn" ~now_ts) in
    check int "the torn row counts today" 1 (int_field "malformed_rows" (read now));
    let today_starts = now -. Float.rem now seconds_per_day in
    let leaves = today_starts +. seconds_per_day +. default_window_seconds in
    check (option (float 0.)) "its day leaving is the next change" (Some leaves)
      (Dashboard_http_keeper_feeds.keeper_costs_next_change
         ~base_path:config.Workspace.base_path ~now);
    check int "the instant before, it counts" 1 (int_field "malformed_rows" (read (leaves -. 1.0)));
    check int "from that instant, it does not" 0 (int_field "malformed_rows" (read leaves)))

let test_cache_telemetry_and_reconciliation () =
  with_workspace "keeper_cost_cache_reconcile" (fun config ->
    let now = Unix.gettimeofday () in
    let ts = now -. 60.0 in
    (* Keeper A: reports cache tokens on turn 1 (50% hit), omits them on turn 2,
       and has 1 subscription null-cost turn. *)
    append_metric config "cache-alpha"
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ "ts_unix", `Float ts
         ; "channel", `String "turn"
         ; "cost_usd", `Float 1.25
         ; "latency_ms", `Int 120
         ; ( "usage"
           , `Assoc
               [ "input_tokens", `Int 1000
               ; "output_tokens", `Int 200
               ; "cache_read_tokens", `Int 600
               ; "cache_creation_tokens", `Int 150
               ; "total_tokens", `Int 1200
               ] )
         ]);
    append_metric config "cache-alpha"
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ "ts_unix", `Float ts
         ; "channel", `String "turn"
         ; "cost_usd", `Null
         ; "latency_ms", `Int 180
         ; ( "usage"
           , `Assoc
               [ "input_tokens", `Int 500
               ; "output_tokens", `Int 100
               ; "cache_read_tokens", `Null
               ; "cache_creation_tokens", `Null
               ; "total_tokens", `Int 600
               ] )
         ]);
    (* Keeper B: never reports cache tokens; 1 explicit $0.0 turn + 1 null subscription turn. *)
    append_metric config "sub-beta"
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ "ts_unix", `Float ts
         ; "channel", `String "turn"
         ; "cost_usd", `Float 0.0
         ; "latency_ms", `Int 80
         ; ( "usage"
           , `Assoc
               [ "input_tokens", `Int 400
               ; "output_tokens", `Int 25
               ; "total_tokens", `Int 425
               ] )
         ]);
    append_metric config "sub-beta"
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ "ts_unix", `Float ts
         ; "channel", `String "turn"
         ; "cost_usd", `Null
         ; "latency_ms", `Int 90
         ; ( "usage"
           , `Assoc
               [ "input_tokens", `Int 800
               ; "output_tokens", `Int 50
               ; "total_tokens", `Int 850
               ] )
         ]);
    let full =
      keeper_cost_aggregates_json
        ~config
        ~keepers:[ make_meta "cache-alpha"; make_meta "sub-beta" ]
        ~window_minutes:60
        ~now_ts:now
    in
    let keepers =
      match Yojson.Safe.Util.member "keepers" full with
      | `List xs -> xs
      | other -> fail ("expected keepers list, got: " ^ Yojson.Safe.to_string other)
    in
    let find_keeper name =
      List.find (fun k -> String.equal (string_field "keeper_name" k) name) keepers
    in
    let alpha = find_keeper "cache-alpha" in
    check int "alpha cache_read_tokens" 600 (int_field "cache_read_tokens" alpha);
    check int "alpha cache_creation_tokens" 150 (int_field "cache_creation_tokens" alpha);
    (* Paired-only cache_hit_pct: 600 / 1000 = 60.0%, NOT diluted by turn 2's 500 input tokens *)
    check (float 0.0001) "alpha cache_hit_pct" 60.0 (float_field "cache_hit_pct" alpha);
    let beta = find_keeper "sub-beta" in
    (* Never fabricate 0.0 when cache telemetry is unreported *)
    null_field "cache_read_tokens" beta;
    null_field "cache_creation_tokens" beta;
    null_field "cache_hit_pct" beta;
    let reconciliation = Yojson.Safe.Util.member "reconciliation" full in
    check (float 0.0001) "keeper_attributed_usd" 1.25
      (float_field "keeper_attributed_usd" reconciliation);
    (* $1.25 is metered; $0.0 + two null turns are subscription_zero_cost_turns (mutually exclusive!) *)
    let metered = int_field "cost_reported_turns" reconciliation in
    let sub_zero = int_field "subscription_zero_cost_turns" reconciliation in
    let unread_cost = int_field "unread_cost_turns" reconciliation in
    let total = int_field "total_turns" reconciliation in
    check int "cost_reported_turns (metered only, excludes $0.0)" 1 metered;
    check int "subscription_zero_cost_turns ($0.0 + null)" 3 sub_zero;
    check int "unread_cost_turns = 0" 0 unread_cost;
    check int "total_turns (window-accurate)" 4 total;
    check int "metered + subscription_zero_cost + unread = total_turns" total
      (metered + sub_zero + unread_cost);
    check bool "stale total_turns_24h key absent" true
      (Yojson.Safe.Util.member "total_turns_24h" reconciliation = `Null);
    check bool "reconciliation note mentions /api/v1/models/metrics" true
      (String.length (string_field "note" reconciliation) > 0))

let test_metrics_snapshot_unreported_cache_roundtrip () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let base_dir = temp_dir "keeper_cost_snapshot_roundtrip" in
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:None);
  let make_run_result ~usage ~inference_telemetry : Masc.Keeper_agent_run.run_result =
    let stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 0 } in
    let prompt_metrics =
      Masc.Keeper_agent_prompt_metrics.build_prompt_metrics
        ~system_prompt:""
        ~dynamic_context:""
        ~user_message:""
    in
    let ctx_composition : Masc.Keeper_agent_prompt_metrics.ctx_composition_metrics =
      { input_tokens = None
      ; input_provenance = None
      ; attribution =
          Masc.Keeper_agent_prompt_metrics.Not_measured
            Masc.Keeper_agent_prompt_metrics.Dispatch_not_reached
      }
    in
    let tool_surface : Masc.Keeper_agent_tool_surface.tool_surface_metrics =
      { turn_lane = Masc.Keeper_agent_tool_surface.Lane_tool_optional
      ; config_root = ""
      ; runtime_config_path = None
      }
    in
    { response_text = "ok"
    ; turn_outcome = Masc.Keeper_turn_outcome.Visible_reply
    ; terminal_effect_receipt = None
    ; model_used = "test-model"
    ; runtime_id = "test-runtime"
    ; max_context = 1000
    ; prompt_metrics
    ; ctx_composition
    ; runtime_observation = None
    ; turn_count = 1
    ; final_agent_core_turn_ordinal = Runtime_agent.final_provider_turn_ordinal stop_reason
    ; usage
    ; usage_reported = true
    ; usage_scope = Runtime_usage_scope.Per_request
    ; tool_calls = []
    ; completion_contract_result =
        Masc.Keeper_execution_receipt.Completion_tool_execution_observed
    ; operator_disposition = None
    ; official_client_settlement = None
    ; history = None
    ; cooperative_boundary = None
    ; trace_ref = None
    ; run_validation = None
    ; stop_reason
    ; inference_telemetry
    ; wire_prompt_tokens = None
    ; tool_surface
    }
  in
  let append_turn ~meta ~turn_id ~usage ~inference_telemetry ~cost_usd =
    let observation =
      Masc.Keeper_world_observation.observe_direct_keeper_msg
        ~config
        ~meta
        ~active_goals:(Ok [])
    in
    (* The reading carries the cache counts the telemetry reports. *)
    let reported : Agent_core.Types.reported_cache_usage =
      match inference_telemetry with
      | Some { Agent_core.Types.reported_cache_usage = Some reported; _ } -> reported
      | Some { reported_cache_usage = None; _ } | None ->
        { cache_creation_input_tokens = None; cache_read_input_tokens = None }
    in
    let sample = Masc.Keeper_client_usage_report.counts_of_usage usage ~reported in
    let usage_resolution : Masc.Keeper_usage_resolution.t =
      { observation = Some sample
      ; basis = Masc.Keeper_usage_resolution.Per_request
      ; delta = Some sample
      ; status = Masc.Keeper_usage_resolution.Exact
      ; observed_at = Time_compat.now ()
      }
    in
    Masc.Keeper_unified_metrics_snapshot.append_metrics_snapshot
      ~config
      ~meta
      ~observation
      ~keeper_turn_id:turn_id
      ~result:(make_run_result ~usage ~inference_telemetry)
      ~latency_ms:100
      ~usage_resolution
      ~turn_cost:cost_usd
      ~channel:Masc.Keeper_world_observation.Reactive
      ~checkpoint_bytes:None
      ~message_count:None
      ()
  in
  let meta_unrep = make_meta "snap-unreported" in
  let meta_rep = make_meta "snap-reported" in
  let unrep_usage : Agent_core.Types.api_usage =
    { input_tokens = 1200
    ; output_tokens = 250
    ; cache_creation_input_tokens = 0
    ; cache_read_input_tokens = 0
    ; cost_usd = Some 0.15
    }
  in
  (* Turn 1: no inference_telemetry at all -> cache tokens must serialize as null *)
  append_turn ~meta:meta_unrep ~turn_id:1 ~usage:unrep_usage
    ~inference_telemetry:None ~cost_usd:0.15;
  (* Turn 2: telemetry with reported_cache_usage = None -> cache tokens must serialize as null *)
  append_turn ~meta:meta_unrep ~turn_id:2 ~usage:unrep_usage
    ~inference_telemetry:(Some Agent_core.Types.default_inference_telemetry) ~cost_usd:0.15;
  (* Turn 3: telemetry reporting cache_read=750 only (creation=None) *)
  let rep_usage : Agent_core.Types.api_usage =
    { input_tokens = 1000
    ; output_tokens = 200
    ; cache_creation_input_tokens = 0
    ; cache_read_input_tokens = 750
    ; cost_usd = Some 0.20
    }
  in
  append_turn ~meta:meta_rep ~turn_id:1 ~usage:rep_usage
    ~inference_telemetry:
      (Some
         { Agent_core.Types.default_inference_telemetry with
           reported_cache_usage =
             Some
               { Agent_core.Types.cache_creation_input_tokens = None
               ; cache_read_input_tokens = Some 750
               }
         })
    ~cost_usd:0.20;
  let full =
    keeper_cost_aggregates_json
      ~config
      ~keepers:[ meta_unrep; meta_rep ]
      ~window_minutes:60
      ~now_ts:(Time_compat.now () +. 1.0)
  in
  let keepers =
    match Yojson.Safe.Util.member "keepers" full with
    | `List xs -> xs
    | other -> fail ("expected keepers list, got: " ^ Yojson.Safe.to_string other)
  in
  let find_keeper name =
    List.find (fun k -> String.equal (string_field "keeper_name" k) name) keepers
  in
  let unrep = find_keeper "snap-unreported" in
  check int "unreported keeper input_tokens summed" 2400 (int_field "total_input_tokens" unrep);
  null_field "cache_read_tokens" unrep;
  null_field "cache_creation_tokens" unrep;
  null_field "cache_hit_pct" unrep;
  let rep = find_keeper "snap-reported" in
  check int "reported keeper cache_read_tokens" 750 (int_field "cache_read_tokens" rep);
  null_field "cache_creation_tokens" rep;
  check (float 0.0001) "reported keeper cache_hit_pct = 75.0" 75.0
    (float_field "cache_hit_pct" rep);
  let reconciliation = Yojson.Safe.Util.member "reconciliation" full in
  check int "reconciliation cost_reported_turns" 3
    (int_field "cost_reported_turns" reconciliation);
  check int "reconciliation subscription_zero_cost_turns" 0
    (int_field "subscription_zero_cost_turns" reconciliation);
  check int "reconciliation unread_cost_turns" 0
    (int_field "unread_cost_turns" reconciliation);
  check bool "note quotes metered turn(s) when sub_zero = 0" true
    (String.starts_with
       ~prefix:"Per-keeper metrics attribute $0.50 across 3 metered turn(s)"
       (string_field "note" reconciliation))

let test_keeper_costs_coalesces_concurrent_windows_and_reflects_appends () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  let base_dir = temp_dir "keeper_costs_coalesce" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) @@ fun () ->
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:None);
  let keeper_name = "coalesce-keeper" in
  let meta = make_meta keeper_name in
  let meta_path = Masc.Keeper_types_profile.keeper_meta_path config keeper_name in
  Fs_compat.mkdir_p (Filename.dirname meta_path);
  (match Masc.Keeper_fs.save_json_atomic meta_path (Masc.Keeper_meta_json.meta_to_json meta) with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta save failed: " ^ detail));
  let append_turn ts cost =
    append_metric config keeper_name
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ ("ts_unix", `Float ts)
         ; ("cost_usd", `Float cost)
         ; ("latency_ms", `Int 120)
         ; ( "usage"
           , `Assoc
               [ ("input_tokens", `Int 100)
               ; ("output_tokens", `Int 50)
               ; ("total_tokens", `Int 150)
               ] )
         ])
  in
  append_turn (Unix.gettimeofday () -. 10.0) 0.25;
  Eio.Switch.run @@ fun sw ->
  let read_pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.clear_for_tests ();
  Domain_pool_ref.set_read read_pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Executor_pool_ref.For_testing.with_read_pool (Domain_pool.executor_pool read_pool) @@ fun () ->
  let occupied, signal_occupied = Eio.Promise.create () in
  let release, signal_release = Eio.Promise.create () in
  let blocker =
    Eio.Executor_pool.submit_fork ~sw (Domain_pool.executor_pool read_pool) ~weight:1.0
      (fun () ->
        Eio.Promise.resolve signal_occupied ();
        Eio.Promise.await release)
  in
  Eio.Promise.await occupied;
  let refreshes = Atomic.make 0 in
  Dashboard_http_keeper_feeds.For_testing.with_keeper_costs_refresh_hook
    (fun ~base_path ->
       if String.equal base_path config.Workspace.base_path then Atomic.incr refreshes)
    (fun () ->
       let w30_p =
         Eio.Fiber.fork_promise ~sw (fun () ->
           Pool_lane.with_read (fun () ->
             Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes:30))
       in
       let w1440_p =
         Eio.Fiber.fork_promise ~sw (fun () ->
           Pool_lane.with_read (fun () ->
             Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes:1440))
       in
       Eio.Fiber.yield ();
       Eio.Promise.resolve signal_release ();
       ignore (Eio.Promise.await_exn blocker);
       let v30 =
         match Eio.Promise.await_exn w30_p with
         | Ok v -> v
         | Error detail -> fail detail
       in
       let v1440 =
         match Eio.Promise.await_exn w1440_p with
         | Ok v -> v
         | Error detail -> fail detail
       in
       check int "concurrent 30m and 1440m keeper_costs share one scan" 1 (Atomic.get refreshes);
       check int "30m answer keeps its window label" 30 v30.Keeper_cost_view.window_minutes;
       check int "1440m answer keeps its window label" 1440 v1440.Keeper_cost_view.window_minutes;
       check int "30m sees initial turn" 1
         v30.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns;
       check int "1440m sees initial turn" 1
         v1440.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns;
       append_turn (Unix.gettimeofday ()) 0.50;
       match
         Pool_lane.with_read (fun () ->
           Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes:1440)
       with
       | Error detail -> fail detail
       | Ok fresh ->
         check int "freshly appended turn is visible immediately" 2
           fresh.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns)

let test_keeper_costs_warm_cache_and_invalidation () =
  let base_dir = temp_dir "keeper_costs_warm_cache" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) @@ fun () ->
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:None);
  let keeper_name = "warm-cache-keeper" in
  let meta = make_meta keeper_name in
  let meta_path = Masc.Keeper_types_profile.keeper_meta_path config keeper_name in
  Fs_compat.mkdir_p (Filename.dirname meta_path);
  (match Masc.Keeper_fs.save_json_atomic meta_path (Masc.Keeper_meta_json.meta_to_json meta) with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta save failed: " ^ detail));
  let append_turn ts cost =
    append_metric config keeper_name
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ ("ts_unix", `Float ts)
         ; ("cost_usd", `Float cost)
         ; ("latency_ms", `Int 90)
         ; ( "usage"
           , `Assoc
               [ ("input_tokens", `Int 40)
               ; ("output_tokens", `Int 20)
               ; ("total_tokens", `Int 60)
               ] )
         ])
  in
  append_turn (Unix.gettimeofday () -. 10.0) 0.15;
  Unix.sleepf 0.08;
  let read_ok window_minutes =
    match Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes with
    | Ok v -> v
    | Error detail -> fail detail
  in
  let v1 = read_ok 1440 in
  let v2 = read_ok 1440 in
  let v30 = read_ok 30 in
  check int "initial 1440m turns" 1 v1.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns;
  check int "warm 1440m turns" 1 v2.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns;
  check int "warm 30m turns" 1 v30.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns;
  append_turn (Unix.gettimeofday ()) 0.35;
  let v3 = read_ok 1440 in
  check int "append invalidates warm cache immediately" 2
    v3.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns;
  let inv_dir = Workspace.keepers_runtime_dir config in
  let saved_inv = inv_dir ^ ".saved" in
  Unix.rename inv_dir saved_inv;
  Out_channel.with_open_bin inv_dir (fun _ -> ());
  Fun.protect
    ~finally:(fun () ->
      Sys.remove inv_dir;
      Unix.rename saved_inv inv_dir)
    (fun () ->
      match Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes:1440 with
      | Error _ -> ()
      | Ok _ -> fail "broken keepers inventory must not return cached keeper_costs");
  let v4 = read_ok 1440 in
  check int "recovers after inventory restore" 2
    v4.Keeper_cost_view.reconciliation.Keeper_cost_view.total_turns

let () =
  run "dashboard_keeper_cost_aggregates"
    [
      ( "keeper cost aggregates",
        [
          test_case "a busy window counts every turn" `Quick
            test_a_busy_window_counts_every_turn;
          test_case "the window start's day file is read" `Quick
            test_the_window_start_day_file_is_read;
          test_case "unknown kinds outside the window are not counted" `Quick
            test_unread_kind_respects_the_window_before_classification;
          test_case "malformed rows are counted" `Quick test_malformed_rows_are_counted;
          test_case "an unreadable store is a failure" `Quick
            test_an_unreadable_store_is_a_failure;
          test_case "window bounds" `Quick test_window_bounds;
          test_case "a second read folds only the rows appended" `Quick
            test_a_second_read_folds_only_the_rows_appended;
          test_case "the next change is when a kept row leaves" `Quick
            test_the_next_change_is_when_a_kept_row_leaves;
          test_case "an unplaced row leaves with its day" `Quick
            test_an_unplaced_row_leaves_with_its_day;
          test_case "accepts only current turn rows" `Quick
            test_only_current_turn_rows_count_as_cost_samples;
          test_case "unreported cost is counted, not summed as zero" `Quick
            test_unreported_cost_is_counted_not_summed_as_zero;
          test_case "all-unreported cost leaves the total unknown" `Quick
            test_all_unreported_cost_leaves_total_unknown;
          test_case "unreported tokens are counted, not summed as zero" `Quick
            test_unreported_tokens_are_counted_not_summed_as_zero;
          test_case "all-unreported tokens leave the totals unknown" `Quick
            test_all_unreported_tokens_leave_totals_unknown;
          test_case "zero-latency uncosted turn is a sample" `Quick
            test_zero_latency_uncosted_turn_is_a_sample;
          test_case "integer cost is reported, missing cost is unread" `Quick
            test_int_cost_is_reported_and_missing_cost_is_unread;
          test_case "unreadable usage is unread" `Quick
            test_unreadable_usage_is_unread;
          test_case "unread turn rows are counted" `Quick
            test_unread_turn_rows_are_counted;
          test_case "rows of an unreadable kind are counted" `Quick
            test_rows_of_an_unreadable_kind_are_counted;
          test_case "cache telemetry and reconciliation" `Quick
            test_cache_telemetry_and_reconciliation;
          test_case "metrics snapshot unreported cache roundtrip" `Quick
            test_metrics_snapshot_unreported_cache_roundtrip;
          test_case "concurrent windows coalesce and reflect appends" `Quick
            test_keeper_costs_coalesces_concurrent_windows_and_reflects_appends;
          test_case "warm cache serves settled reads and invalidates on append or fault" `Quick
            test_keeper_costs_warm_cache_and_invalidation;
        ] );
    ]
