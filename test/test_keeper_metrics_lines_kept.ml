(** The text of a Keeper's newest metrics rows is a fact of the Keeper's
    metrics store, kept in memory by the process that writes the store
    ([Keeper_status_metrics.newest_metrics_lines_result], RFC "Keeper row
    facts are kept in memory by their writers", layer 3).

    The rows go through the writer the Keeper's turn and its heartbeat loop
    use, [Keeper_types_support.append_keeper_metrics].

    What is pinned:

    1. Every row appended moves the kept lines, with the store's day files
       gone: no file is read for them. The Keeper list's recent tools and
       the metrics chart answer from them.
    2. The lines are the newest [recent_metrics_row_count] rows, oldest
       first, and are what the files say.
    3. A store the strict read refuses: the strict reader says so and keeps
       nothing, and the recent activity reads the rows it shows.
    4. The recent activity reads no further back than the rows it shows: a
       day entry behind them that cannot be read does not reach it.
    5. Held lines are answered without the fiber giving up its turn. *)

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

(* The rows the recent activity of the Keeper row shows. *)
let activity config newest_metrics =
  match Keeper_status_metrics.recent_activity_rows config ~keeper_name ~newest_metrics with
  | Ok rows -> rows
  | Error detail -> fail detail
;;

let activity_numbers rows =
  List.map (fun json -> Yojson.Safe.Util.(json |> member "row" |> to_int)) rows
;;

let shown config =
  let newest_metrics = Keeper_status_metrics.newest_metrics_observation config ~keeper_name in
  activity_numbers (activity config newest_metrics)
;;

let meta =
  lazy
    (match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]) with
     | Ok meta -> meta
     | Error detail -> failwith detail)
;;

(* The recent tools of a Keeper row. *)
let recent_tools config =
  match
    Operator_control_snapshot_tool_audit.read
      config
      (Lazy.force meta)
      ~newest_lines:(Keeper_status_metrics.newest_metrics_observation config ~keeper_name)
  with
  | Operator_control_snapshot_tool_audit.Read audit ->
    audit.Operator_control_snapshot_tool_audit.recent_tool_names
  | Operator_control_snapshot_tool_audit.Unreadable detail -> fail detail
;;

(* How many rows the metrics chart of the Keeper looked at. *)
let chart_rows config =
  let request =
    Httpun.Request.create `GET ("/api/v1/keepers/" ^ keeper_name ^ "/metrics")
  in
  match
    Server_dashboard_http_keeper_api.keeper_metrics_response ~config ~keeper_name request
  with
  | `OK, json -> Yojson.Safe.Util.(json |> member "scanned_rows" |> to_int)
  | (`Bad_request | `Service_unavailable), json -> fail (Yojson.Safe.to_string json)
;;

(* The store's day files go, and nobody is told. *)
let remove_day_files config =
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  let listed = function
    | Ok paths -> paths
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
  in
  Dated_jsonl.prepare_for_directory_removal store;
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
  check (list int) "the recent activity" [ 1; 2; 3 ] (shown config);
  check
    (list string)
    "the recent tools come from the kept lines"
    [ "second_tool"; "first_tool" ]
    (recent_tools config);
  check int "the chart looks at the kept lines" 3 (chart_rows config);
  (* The files hold the heartbeat and the second turn. *)
  Dated_jsonl.directories_removed ();
  check answer "as the files say" (Ok [ 2; 3 ]) (kept config);
  check (list string) "the recent tools of the files" [ "second_tool" ] (recent_tools config);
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

let window config =
  match Keeper_status_metrics.newest_metrics_observation config ~keeper_name with
  | Ok observation -> observation
  | Error error -> fail (Dated_jsonl.read_error_to_string error)
;;

let test_recent_activity_follows_its_observation_without_holding_the_response () =
  with_workspace
  @@ fun config ->
  append config (turn 1 "first");
  let previous = Ok (window config) in
  let dropped =
    let rows = activity config previous in
    check (list int) "first read" [ 1 ] (activity_numbers rows);
    let weak = Weak.create 1 in
    Weak.set weak 0 (Some rows);
    weak
  in
  Gc.full_major ();
  Gc.full_major ();
  check bool "a held metrics window releases the response" false (Weak.check dropped 0);
  append config (heartbeat 2);
  check (list int) "previous window after collection and append" [ 1 ]
    (activity_numbers (activity config previous));
  check (list int) "current window after append" [ 1; 2 ] (shown config)
;;

let test_recent_tools_follow_the_observed_window () =
  with_workspace
  @@ fun config ->
  append config (turn 1 "first");
  let previous = window config in
  let ready = Atomic.make 0 and start = Atomic.make false in
  let reader () =
    Atomic.incr ready;
    while not (Atomic.get start) do Domain.cpu_relax () done;
    Keeper_status_metrics.recent_tool_names previous
  in
  let first = Domain.spawn reader and second = Domain.spawn reader in
  while Atomic.get ready < 2 do Domain.cpu_relax () done;
  Atomic.set start true;
  append config (turn 2 "second");
  let current = window config in
  check (list string) "first reader" [ "first" ] (Domain.join first);
  check (list string) "second reader" [ "first" ] (Domain.join second);
  check (list string) "new window" [ "second"; "first" ]
    (Keeper_status_metrics.recent_tool_names current);
  remove_day_files config;
  Dated_jsonl.directories_removed ();
  check (list string) "after the files go" [] (recent_tools config);
  check (list string) "the first observation is still its own" [ "first" ]
    (Keeper_status_metrics.recent_tool_names previous);
  check (list string) "the other observation is still its own" [ "second"; "first" ]
    (Keeper_status_metrics.recent_tool_names current)
;;

let test_a_malformed_row_still_warns_on_each_visit () =
  with_workspace
  @@ fun config ->
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  let month = Filename.concat (Dated_jsonl.base_dir store) "2026-01" in
  Fs_compat.mkdir_p month;
  Out_channel.with_open_text (Filename.concat month "01.jsonl") (fun output ->
    Printf.fprintf output "%s\n  \n{bad\n%s\n"
      (Yojson.Safe.to_string (turn 1 "older")) (Yojson.Safe.to_string (turn 2 "newer")));
  let observation = window config in
  let capture = Filename.concat config.base_path "warnings" in
  Out_channel.with_open_bin capture (fun output ->
    flush stderr;
    let saved = Unix.dup Unix.stderr in
    Fun.protect
      ~finally:(fun () -> flush stderr; Unix.dup2 saved Unix.stderr; Unix.close saved)
      (fun () ->
         Unix.dup2 (Unix.descr_of_out_channel output) Unix.stderr;
         for _ = 1 to 2 do
           check (list string) "valid rows in their original order" [ "newer"; "older" ]
             (Keeper_status_metrics.recent_tool_names observation);
           check (list int) "recent activity keeps ledger order" [ 1; 2 ]
             (activity_numbers (activity config (Ok observation)))
         done));
  let warnings = In_channel.with_open_bin capture In_channel.input_lines in
  List.iter (fun source ->
    let prefix = Printf.sprintf "[fs_compat] malformed JSONL (%s) line 2:" source in
    check int ("one warning per visit from " ^ source) 2
      (List.length (List.filter (String.starts_with ~prefix) warnings)))
    [ "operator_tool_audit_keeper_metrics"; "operator_recent_keeper_metrics" ]
;;

let refused config =
  match Keeper_status_metrics.newest_metrics_lines_result config ~keeper_name with
  | Ok _ -> fail "the strict reader read a store the strict read refuses"
  | Error (_ : Dated_jsonl.read_error) -> ()
;;

(* A name beside the months that the layout does not make. The strict read
   refuses the store and keeps nothing. The recent activity passes the name
   over, as it did before the lines were kept.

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
  check (list int) "the recent activity" [ 1; 2 ] (shown config);
  Sys.remove foreign;
  remove_day_files config;
  check answer "the refused read kept nothing" (Ok []) (kept config)
;;

(* The newest day file holds more rows than the recent activity shows, and a
   month behind it holds a day entry that is a directory. The strict read
   goes back for its whole window and refuses the store. The recent activity
   has its rows from the newest file and opens nothing behind it; a read
   that went back for the whole window raised there, and the Keeper's row
   was lost with it. *)
let test_the_recent_activity_reads_no_further_back_than_it_shows () =
  with_workspace
  @@ fun config ->
  let shows = Keeper_status_metrics.recent_activity_row_count in
  for number = 1 to shows + 1 do
    append config (heartbeat number)
  done;
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  let behind = Filename.concat (Dated_jsonl.base_dir store) "2000-01" in
  Fs_compat.mkdir_p (Filename.concat behind "01.jsonl");
  refused config;
  check
    (list int)
    "the newest rows, from the newest file"
    (List.init shows (fun index -> index + 2))
    (shown config)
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
       check answer "held" (Ok [ 1 ]) (kept config);
       check (list int) "held, for the recent activity" [ 1 ] (shown config)))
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
            "concurrent readers retain the window they observed"
            `Quick
            test_recent_tools_follow_the_observed_window
        ; test_case
            "recent activity follows the window and releases its response"
            `Quick
            test_recent_activity_follows_its_observation_without_holding_the_response
        ; test_case
            "a malformed row still warns on every visit"
            `Quick
            test_a_malformed_row_still_warns_on_each_visit
        ; test_case
            "a store the strict read refuses"
            `Quick
            test_a_store_the_strict_read_refuses
        ; test_case
            "the recent activity reads no further back than it shows"
            `Quick
            test_the_recent_activity_reads_no_further_back_than_it_shows
        ; test_case
            "held lines are answered without waiting"
            `Quick
            test_held_lines_are_answered_without_waiting
        ] )
    ]
;;
