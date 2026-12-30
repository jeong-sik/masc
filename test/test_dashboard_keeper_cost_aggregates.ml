open Alcotest

module Workspace = Masc.Workspace
module Keeper_types_support = Masc.Keeper_types_support
module Keeper_metrics_record = Masc.Keeper_metrics_record
open Masc.Keeper_cost_view

let aggregates = Dashboard_http_keeper_feeds.keeper_cost_aggregates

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

let keeper_item (view : t) =
  match view.keepers with
  | [ row ] -> row
  | rows -> failf "expected exactly one keeper aggregate, got %d" (List.length rows)

let row_of (view : t) name =
  match List.find_opt (fun row -> String.equal row.keeper_name name) view.keepers with
  | Some row -> row
  | None -> failf "no aggregate for %s" name

(* The turns the window counts over every listed Keeper. *)
let turns (view : t) =
  List.fold_left (fun turns row -> turns + row.sample_count) 0 view.keepers

(* The rows a read could not place or read: what makes its sums a floor. *)
let read_rows (row : keeper_row) =
  match row.metrics_read with
  | Read { malformed_rows; unread_turn_rows } -> malformed_rows, unread_turn_rows
  | Failed { reason } -> failf "the metrics store was not read: %s" reason

let malformed_rows row = fst (read_rows row)
let unread_turn_rows row = snd (read_rows row)

let samples = testable
    (fun ppf { reported; unreported; unread } ->
      Format.fprintf ppf "%d reported, %d unreported, %d unread" reported unreported unread)
    (fun (a : sample_counts) b -> a = b)

(* Every turn row lands in exactly one of reported, unreported, unread, for
   cost and for tokens alike; a path that skips a tally shows up here. *)
let check_partition (row : keeper_row) =
  List.iter
    (fun (name, counts) ->
      check int (name ^ " readings partition the samples") row.sample_count
        (counts.reported + counts.unreported + counts.unread))
    [ "cost", row.cost_samples; "tokens", row.tokens_samples ]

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
    aggregates
      ~config ~keepers:[ meta ] ~window_minutes:60 ~now_ts:(Unix.gettimeofday ())
    |> keeper_item
  in
  check int "only current turns counted" 2 aggregate.sample_count;
  check_partition aggregate;
  check (option (float 0.0001)) "total cost excludes retired rows and heartbeat" (Some 0.5)
    aggregate.total_cost_usd;
  check (option int) "input tokens include nested current schema" (Some 17)
    aggregate.total_input_tokens;
  check (option int) "output tokens include nested current schema" (Some 8)
    aggregate.total_output_tokens;
  check (option int) "total tokens include nested current schema" (Some 25)
    aggregate.total_tokens;
  check (option (float 0.0001)) "p50 latency excludes snapshots" (Some 100.0)
    aggregate.p50_latency_ms;
  check (option (float 0.0001)) "p95 latency excludes snapshots" (Some 100.0)
    aggregate.p95_latency_ms;
  check int "every counted turn reported a cost" 2 aggregate.cost_samples.reported;
  check int "no counted turn left its cost out" 0 aggregate.cost_samples.unreported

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
  aggregates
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
  check int "all three turns are samples" 3 aggregate.sample_count;
  check_partition aggregate;
  check int "one turn reported its cost" 1 aggregate.cost_samples.reported;
  check int "two turns did not report a cost" 2 aggregate.cost_samples.unreported;
  check (option (float 0.0001)) "sum covers only the reported cost" (Some 0.25)
    aggregate.total_cost_usd;
  check (option int) "tokens of unreported-cost turns still add up" (Some 3010)
    aggregate.total_tokens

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
  check int "no turn reported a cost" 0 aggregate.cost_samples.reported;
  check int "both turns left their cost out" 2 aggregate.cost_samples.unreported;
  check (option (float 0.0001)) "the total stays unknown when no turn reported a cost" None
    aggregate.total_cost_usd;
  check (option int) "tokens are still counted" (Some 3000) aggregate.total_tokens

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
  check int "an unplaceable row and an in-window row with no latency" 2
    (unread_turn_rows aggregate);
  check int "both placed turns are samples" 2 aggregate.sample_count;
  check_partition aggregate;
  check (option (float 0.0001)) "cost survives unreadable latency" (Some 1.25)
    aggregate.total_cost_usd;
  check (option int) "independent token totals survive" (Some 20) aggregate.total_tokens;
  check (option (float 0.)) "only the measured latency contributes" (Some 100.)
    aggregate.p95_latency_ms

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
  check int "another schema and no kind are counted" 2 (unread_turn_rows aggregate);
  check int "the readable turn is the one sample" 1
    aggregate.sample_count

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
  check int "both turns are samples" 2 aggregate.sample_count;
  check_partition aggregate;
  check int "one turn reported tokens" 1 aggregate.tokens_samples.reported;
  check int "one turn did not report tokens" 1 aggregate.tokens_samples.unreported;
  check int "no token field was unreadable" 0 aggregate.tokens_samples.unread;
  check (option int) "input sum covers only the reported turn" (Some 7)
    aggregate.total_input_tokens;
  check (option int) "output sum covers only the reported turn" (Some 3)
    aggregate.total_output_tokens;
  check (option int) "total sum covers only the reported turn" (Some 10) aggregate.total_tokens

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
  check int "no turn reported tokens" 0 aggregate.tokens_samples.reported;
  check int "both turns left their tokens out" 2 aggregate.tokens_samples.unreported;
  check (option int) "total input tokens is unknown" None aggregate.total_input_tokens;
  check (option int) "total output tokens is unknown" None aggregate.total_output_tokens;
  check (option int) "total tokens is unknown" None aggregate.total_tokens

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
  check int "the turn is a sample" 1 aggregate.sample_count;
  check_partition aggregate;
  check int "its cost is counted as unreported" 1 aggregate.cost_samples.unreported;
  check (option int) "its tokens add up" (Some 42) aggregate.total_tokens;
  check (option (float 0.0001)) "its latency is in the percentiles" (Some 0.0)
    aggregate.p50_latency_ms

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
  check int "both rows are samples" 2 aggregate.sample_count;
  check_partition aggregate;
  check int "the integer cost is reported" 1 aggregate.cost_samples.reported;
  check int "the missing cost is unread" 1 aggregate.cost_samples.unread;
  check int "the missing cost is not an unreported cost" 0 aggregate.cost_samples.unreported;
  check (option (float 0.0001)) "the integer cost is summed" (Some 2.0) aggregate.total_cost_usd;
  check (option int) "tokens of the row without a cost still add up" (Some 12)
    aggregate.total_tokens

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
  check int "the row is a sample" 1 aggregate.sample_count;
  check_partition aggregate;
  check int "its tokens are unread" 1 aggregate.tokens_samples.unread;
  check int "its tokens are not unreported" 0
    aggregate.tokens_samples.unreported;
  check (option int) "total tokens is unknown" None aggregate.total_tokens;
  check (option (float 0.0001)) "its cost still adds up" (Some 0.5) aggregate.total_cost_usd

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
  aggregates
    ~config ~keepers:[ make_meta keeper_name ] ~window_minutes ~now_ts
  |> keeper_item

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
  check int "every turn in the window is a sample" turns aggregate.sample_count;
  check (option int) "every token adds up" (Some (turns * 10)) aggregate.total_tokens;
  check (pair int int) "the whole window was read" (0, 0) (read_rows aggregate)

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
  check int "the start, the edge turn and today's turn count" 3 aggregate.sample_count;
  check (option int) "the turn before the start does not" (Some 1110) aggregate.total_tokens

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
    (unread_turn_rows aggregate);
  check int "no outside row is a sample" 0 aggregate.sample_count;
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
    (unread_turn_rows uncertain)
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
  check int "the torn row is counted" 1 (malformed_rows aggregate);
  check int "the whole turn still counts" 1 aggregate.sample_count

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
  let nothing = { reported = 0; unreported = 0; unread = 0 } in
  (match aggregate.metrics_read with
   | Failed { reason } -> check bool "the failure says why" true (String.length reason > 0)
   | Read _ -> fail "the unreadable store was read");
  check int "no fragment is counted" 0 aggregate.sample_count;
  check samples "no cost sample is counted" nothing aggregate.cost_samples;
  check samples "no token sample is counted" nothing aggregate.tokens_samples;
  check (option (float 0.0001)) "the cost is unknown" None aggregate.total_cost_usd;
  check (option int) "the tokens are unknown" None aggregate.total_tokens;
  check (option (float 0.0001)) "p50 is unknown" None aggregate.p50_latency_ms;
  check (option (float 0.0001)) "p95 is unknown" None aggregate.p95_latency_ms

module Feeds = Dashboard_http_keeper_feeds

let window_result = result int string

(* A window outside [1, max] is refused rather than clamped or read from every
   day file the store has. *)
let test_window_bounds () =
  let max = Feeds.keeper_costs_max_window_minutes in
  check window_result "one minute is the least" (Ok 1) (Feeds.keeper_costs_window_of_minutes 1);
  check window_result "the maximum is accepted" (Ok max)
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
  aggregates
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
    check (option int) "the first read takes the row" (Some 10)
      (aggregate_at config ~keeper_name:"kept" ~now_ts:now).total_tokens;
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
    check (option int) "the second read adds only the appended row" (Some 15)
      aggregate.total_tokens;
    check int "both turns are samples" 2 aggregate.sample_count)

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
      (aggregate_at config ~keeper_name:"leaving" ~now_ts:(ts +. default_window_seconds)).sample_count;
    check int "from that instant, it does not" 0
      (aggregate_at config ~keeper_name:"leaving" ~now_ts:leaves).sample_count;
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
    let read now_ts = malformed_rows (aggregate_at config ~keeper_name:"torn" ~now_ts) in
    check int "the torn row counts today" 1 (read now);
    let today_starts = now -. Float.rem now seconds_per_day in
    let leaves = today_starts +. seconds_per_day +. default_window_seconds in
    check (option (float 0.)) "its day leaving is the next change" (Some leaves)
      (Dashboard_http_keeper_feeds.keeper_costs_next_change
         ~base_path:config.Workspace.base_path ~now);
    check int "the instant before, it counts" 1 (read (leaves -. 1.0));
    check int "from that instant, it does not" 0 (read leaves))

let test_cache_evidence_in_cost_window () =
  let ts = Unix.gettimeofday () -. 1. in
  let turn ?(input = 100) ?(outer = "trusted") ?(extra = []) reads =
    let usage = `Assoc
        (["input_tokens", `Int input; "output_tokens", `Int 0; "total_tokens", `Int input;
          "cache_read_tokens", `Int reads] @ extra) in
    ("usage_trust", `String outer) ::
    row_with ~ts ~latency_ms:70 ~cost:(Some (`Int 1)) ~usage
  in
  let read suffix rows =
    run_keeper_aggregate ~prefix:("keeper_pair_" ^ suffix) ~keeper_name:"window" rows
  in
  let creation n = "cache_creation_tokens", `Int n in
  let trusted = "usage_trust", `String "trusted" in
  let valid = turn ~outer:"missing" ~extra:[trusted; creation 5] 20 in
  let mixed = read "mixed"
      [ valid; turn 0; turn 150; turn ~extra:[creation 11] 90
      ; turn ~extra:[creation 0; creation 1] 100
      ; turn ~extra:["cache_read_tokens", `Int 0] 100
      ; turn ~extra:[trusted; "usage_anomaly", `Bool true] 100
      ; turn ~extra:["usage_trust", `String "untrusted"] 100
      ; turn ~extra:["resolution_status", `String "baseline_missing"] 100
      ; turn ~extra:["cache_creation_tokens", `String "0"] 100
      ] in
  check_partition mixed;
  check (option (float 1e-8)) "only two consistent splits, including explicit zero" (Some 10.)
    mixed.cache_hit_pct;
  check (option int) "split damage leaves independently measured input" (Some 700)
    mixed.total_input_tokens;
  check (option (float 0.)) "a rejected counter does not erase an independent price"
    (Some 10.) mixed.total_cost_usd;
  let bad_total = row_with ~ts ~latency_ms:1 ~cost:(Some (`Int 1))
      ~usage:(`Assoc ["input_tokens", `Int 100; "output_tokens", `Int 1;
                       "total_tokens", `Int 202; "cache_read_tokens", `Int 100]) in
  let inconsistent = read "inconsistent" [bad_total; valid] in
  check (option (float 1e-8)) "contradictory total cannot participate in the cache share"
    (Some 20.) inconsistent.cache_hit_pct;
  check int "the inconsistent token row is unread" 1 inconsistent.tokens_samples.unread;
  let impossible = read "impossible" [turn 150; turn ~extra:[creation 11] 90] in
  check (option (float 0.)) "no clamping to 100" None impossible.cache_hit_pct;
  let huge = read "overflow" [turn ~input:max_int max_int; turn 100; valid] in
  check_partition huge;
  check (option (float 0.)) "overflow cannot resurrect a suffix" None huge.cache_hit_pct;
  check (option int) "overflow cannot become a negative count" None huge.total_tokens;
  check (option (float 0.)) "other measurements still contribute" (Some 3.) huge.total_cost_usd
;;

let test_cache_telemetry () =
  with_workspace "keeper_cost_cache_reconcile" (fun config ->
    let now = Unix.gettimeofday () in
    let ts = now -. 60.0 in
    (* Keeper A: reports cache tokens on turn 1 (60% hit), omits them on turn 2,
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
      aggregates
        ~config
        ~keepers:[ make_meta "cache-alpha"; make_meta "sub-beta" ]
        ~window_minutes:60
        ~now_ts:now
    in
    let alpha = row_of full "cache-alpha" in
    (* Paired-only cache_hit_pct: 600 / 1000 = 60.0%, NOT diluted by turn 2's 500 input tokens *)
    check (option (float 0.0001)) "alpha cache_hit_pct" (Some 60.0) alpha.cache_hit_pct;
    let beta = row_of full "sub-beta" in
    (* Never fabricate 0.0 when cache telemetry is unreported *)
    check (option (float 0.0001)) "cache hit pct is unknown" None beta.cache_hit_pct;
    check samples "alpha reported one cost and left one out"
      { reported = 1; unreported = 1; unread = 0 } alpha.cost_samples;
    (* An explicit $0 is a reported cost; a null is not. *)
    check samples "beta reported one cost and left one out"
      { reported = 1; unreported = 1; unread = 0 } beta.cost_samples;
    check (option (float 0.0001)) "beta reported $0" (Some 0.0) beta.total_cost_usd)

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
    aggregates
      ~config
      ~keepers:[ meta_unrep; meta_rep ]
      ~window_minutes:60
      ~now_ts:(Time_compat.now () +. 1.0)
  in
  let unrep = row_of full "snap-unreported" in
  check (option int) "unreported keeper input_tokens summed" (Some 2400) unrep.total_input_tokens;
  check (option (float 0.0001)) "cache hit pct is unknown" None unrep.cache_hit_pct;
  let rep = row_of full "snap-reported" in
  check (option (float 0.0001)) "reported keeper cache_hit_pct = 75.0" (Some 75.0)
    rep.cache_hit_pct;
  (* The cache reads and writes each stored row says. *)
  let stored_cache_counts keeper_name =
    Dated_jsonl.read_recent
      (Keeper_types_support.keeper_metrics_store config keeper_name) 10
    |> List.map (fun row ->
         let open Yojson.Safe.Util in
         let usage = row |> member "usage" in
         ( usage |> member "cache_read_tokens" |> to_int_option
         , usage |> member "cache_creation_tokens" |> to_int_option ))
  in
  let cache_counts = list (pair (option int) (option int)) in
  check cache_counts "an unreported cache count is stored as null"
    [ None, None; None, None ] (stored_cache_counts "snap-unreported");
  check cache_counts "only the reported cache count is stored"
    [ Some 750, None ] (stored_cache_counts "snap-reported");
  check samples "both unreported-cache turns reported their cost"
    { reported = 2; unreported = 0; unread = 0 } unrep.cost_samples;
  check samples "the reported-cache turn reported its cost"
    { reported = 1; unreported = 0; unread = 0 } rep.cost_samples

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
       check int "30m answer keeps its window label" 30 v30.window_minutes;
       check int "1440m answer keeps its window label" 1440 v1440.window_minutes;
       check int "30m sees initial turn" 1
         (turns v30);
       check int "1440m sees initial turn" 1 (turns v1440);
       append_turn (Unix.gettimeofday ()) 0.50;
       match
         Pool_lane.with_read (fun () ->
           Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes:1440)
       with
       | Error detail -> fail detail
       | Ok fresh ->
         check int "freshly appended turn is visible immediately" 2 (turns fresh))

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
  check int "initial 1440m turns" 1 (turns v1);
  check int "warm 1440m turns" 1 (turns v2);
  check int "warm 30m turns" 1 (turns v30); append_turn (Unix.gettimeofday ()) 0.35;
  let v3 = read_ok 1440 in
  check int "append invalidates warm cache immediately" 2 (turns v3);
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
  check int "recovers after inventory restore" 2 (turns v4)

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
          test_case "cache telemetry" `Quick
            test_cache_telemetry;
          test_case "only consistent cache pairs contribute to the Keeper window" `Quick
            test_cache_evidence_in_cost_window;
          test_case "metrics snapshot unreported cache roundtrip" `Quick
            test_metrics_snapshot_unreported_cache_roundtrip;
          test_case "concurrent windows coalesce and reflect appends" `Quick
            test_keeper_costs_coalesces_concurrent_windows_and_reflects_appends;
          test_case "warm cache serves settled reads and invalidates on append or fault" `Quick
            test_keeper_costs_warm_cache_and_invalidation;
        ] );
    ]
