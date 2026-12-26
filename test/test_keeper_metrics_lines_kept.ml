(** The text of a Keeper's newest metrics rows is a fact of the Keeper's
    metrics store, kept in memory by the process that writes the store
    ([Keeper_status_metrics.newest_metrics_lines_result], RFC "Keeper row
    facts are kept in memory by their writers", layer 3).

    The rows go through the writer the Keeper's turn and its heartbeat loop
    use, [Keeper_types_support.append_keeper_metrics].

    What is pinned:

    1. Every row appended moves the kept lines, with the store's day files
       gone: no file is read for them. The metrics chart answers from them.
    2. The lines are the newest [recent_metrics_row_count] rows, oldest
       first, and are what the files say.
    3. A store the strict read refuses: the strict reader says so and keeps
       nothing.
    4. Held lines are answered without the fiber giving up its turn. *)

open Alcotest
open Masc

let keeper_name = "metrics-lines-kept"

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "keeper_metrics_lines_kept_" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () -> f (Workspace.default_config base_path))
;;

(* Each row carries its number, so a line is told by the row it came from
   and not by how the writer spelled it. *)
let turn number tool_name =
  `Assoc
    (Keeper_metrics_record.fields Keeper_metrics_record.Turn
     @ [ "ts", `String "2026-11-19T00:00:01Z"
       ; "channel", `String "turn"
       ; "row", `Int number
       ; "tool_call_count", `Int 1
       ; "tools_used", `List [ `String tool_name ]
       ])
;;

let heartbeat number =
  `Assoc
    (Keeper_metrics_record.fields Keeper_metrics_record.Heartbeat
     @ [ "ts", `String "2026-11-19T00:00:02Z"
       ; "channel", `String "heartbeat"
       ; "row", `Int number
       ])
;;

let append config row = Keeper_types_support.append_keeper_metrics config keeper_name row

let numbers lines =
  List.map
    (fun line ->
       match Dated_jsonl.parse_line line with
       | Error detail -> failf "a line that is not JSON (%s): %s" detail line
       | Ok json ->
         (match Yojson.Safe.Util.member "row" json with
          | `Int number -> number
          | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ ->
            failf "a line without its row number: %s" line))
    lines
;;

(* The rows of the kept lines, as the strict reader gives them. *)
let kept config =
  match Keeper_status_metrics.newest_metrics_lines_result config ~keeper_name with
  | Ok lines -> Ok (numbers lines)
  | Error error -> Error (Dated_jsonl.read_error_to_string error)
;;

let answer = result (list int) string

(* How many rows the metrics chart of the Keeper looked at. *)
let chart_rows config =
  match Keeper_metrics_window.read config ~keeper_name with
  | Ok { Keeper_metrics_window.scanned_rows; _ } -> scanned_rows
  | Error (Keeper_metrics_window.Store_unavailable detail) -> fail detail
  | Error Keeper_metrics_window.Projection_disagrees ->
    fail "the window counted more rows than the store handed back"
;;

(* The window once required two fields the writer had stopped writing, and a
   Keeper with hundreds of turns showed none (#32971). *)
let test_a_turn_row_as_written_is_a_point_of_the_chart () =
  let row tool =
    `Assoc
      (Keeper_metrics_record.fields Keeper_metrics_record.Turn
       @ [ "ts", `String "2026-07-30T00:00:00Z"
         ; "ts_unix", `Float 1.0
         ; "channel", `String "turn"
         ; "trace_id", `String "trace-current"
         ; "latency_ms", `Int 1
         ; "turn_mode", `String "tool_use"
         ; "tools_used", `List [ `String tool ]
         ; "tool_call_count", `Int 1
         ])
  in
  let { Keeper_metrics_window.series; summary } =
    Keeper_metrics_window.of_rows [ row "tool_execute"; row "tool_read" ]
  in
  check int "points" 2 (List.length series);
  check int "samples" 2 summary.sample_points;
  check int "turns" 2 summary.turn_points;
  check int "tool calls" 2 summary.tool_call_count
;;

(* The store's day files go, and nobody is told. *)
let remove_day_files config =
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  let listed = function
    | Ok paths -> paths
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
  in
  Dated_jsonl.close store;
  List.iter
    (fun month ->
       List.iter Sys.remove (listed (Dated_jsonl.day_file_paths_newest_first_result month)))
    (listed (Dated_jsonl.month_dir_paths_newest_first_result store))
;;

(* After the day files go the first turn is only in memory. The readers that
   still tell of it read no file. *)
let test_the_lines_follow_the_rows_appended () =
  with_workspace
  @@ fun config ->
  check answer "a Keeper without a row" (Ok []) (kept config);
  append config (turn 1 "first_tool");
  check answer "the first row" (Ok [ 1 ]) (kept config);
  remove_day_files config;
  check answer "with the day files gone" (Ok [ 1 ]) (kept config);
  append config (heartbeat 2);
  append config (turn 3 "second_tool");
  check answer "the rows appended since" (Ok [ 1; 2; 3 ]) (kept config);
  check int "the chart looks at the kept lines" 3 (chart_rows config);
  (* The files hold the heartbeat and the second turn. *)
  Dated_jsonl.directories_removed ();
  check answer "as the files say" (Ok [ 2; 3 ]) (kept config);
  check int "the chart of the files" 2 (chart_rows config)
;;

let test_the_lines_are_the_newest_rows () =
  with_workspace
  @@ fun config ->
  let count = Keeper_status_metrics.recent_metrics_row_count in
  append config (heartbeat 1);
  check answer "the first row" (Ok [ 1 ]) (kept config);
  for number = 2 to count + 5 do
    append config (heartbeat number)
  done;
  let newest = List.init count (fun index -> index + 6) in
  check answer "the newest rows, oldest first" (Ok newest) (kept config);
  Dated_jsonl.directories_removed ();
  check answer "as the files say" (Ok newest) (kept config)
;;

let refused config =
  match Keeper_status_metrics.newest_metrics_lines_result config ~keeper_name with
  | Ok _ -> fail "the strict reader read a store the strict read refuses"
  | Error (_ : Dated_jsonl.read_error) -> ()
;;

(* A name beside the months that the layout does not make. The strict read
   refuses the store and keeps nothing.

   Nothing kept: the name and the day files then go with nobody told, and
   the strict read finds a store without a row. Rows kept by the refused
   read would be answered here. *)
let test_a_store_the_strict_read_refuses () =
  with_workspace
  @@ fun config ->
  append config (heartbeat 1);
  append config (heartbeat 2);
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  let foreign = Filename.concat (Dated_jsonl.base_dir store) "invalid-layout" in
  Out_channel.with_open_text foreign (fun channel -> output_string channel "not a month");
  refused config;
  Sys.remove foreign;
  remove_day_files config;
  check answer "the refused read kept nothing" (Ok []) (kept config)
;;

(* How many turns a fiber that is ready to run gets while [read] is called
   fifty times. Fibers of one domain take turns only where one of them
   waits, so a read that never waits gives the fiber beside it none. A read
   that asks the file system through Eio waits for a worker thread, and the
   fiber beside it runs. *)
let turns_of_a_fiber_beside read =
  Eio.Switch.run
  @@ fun sw ->
  let turns = ref 0 in
  let stop = ref false in
  Eio.Fiber.fork ~sw (fun () ->
    while not !stop do
      incr turns;
      Eio.Fiber.yield ()
    done);
  Eio.Fiber.yield ();
  let before = !turns in
  for _ = 1 to 50 do
    read ()
  done;
  let during = !turns - before in
  stop := true;
  during
;;

(* The server turns the Eio mutex guards on ([bin/main_eio.ml]), and then a
   store's handle is fetched under an [Eio.Mutex]. The reads below go the way
   the server's do. *)
let with_the_servers_guards f =
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable f
;;

let test_held_lines_are_answered_without_waiting () =
  with_workspace
  @@ fun config ->
  with_the_servers_guards
  @@ fun () ->
  append config (heartbeat 1);
  check answer "read and kept" (Ok [ 1 ]) (kept config);
  check
    int
    "the fiber beside got no turn"
    0
    (turns_of_a_fiber_beside (fun () ->
       check answer "held" (Ok [ 1 ]) (kept config)))
;;

(* The rows are appended in the server, the process that writes the store and
   keeps its facts in memory. *)
let () =
  Fact_cell.keep_in_this_process ();
  run
    "keeper_metrics_lines_kept"
    [ ( "the newest metrics rows are the store's kept lines"
      , [ test_case
            "the lines follow the rows appended"
            `Quick
            test_the_lines_follow_the_rows_appended
        ; test_case
            "the lines are the newest rows"
            `Quick
            test_the_lines_are_the_newest_rows
        ; test_case
            "a store the strict read refuses"
            `Quick
            test_a_store_the_strict_read_refuses
        ; test_case
            "a turn row as written is a point of the chart"
            `Quick
            test_a_turn_row_as_written_is_a_point_of_the_chart
        ; test_case
            "held lines are answered without waiting"
            `Quick
            test_held_lines_are_answered_without_waiting
        ] )
    ]
;;
