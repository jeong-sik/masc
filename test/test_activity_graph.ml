module Lib = Masc

open Alcotest

let test_dir () =
  let tmp = Filename.temp_file "masc_activity_graph" "" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  tmp

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Sys.readdir path |> Array.iter (fun name -> rm (Filename.concat path name));
        Unix.rmdir path
      end else
        Sys.remove path
  in
  rm dir

let with_config f =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      let config = Lib.Workspace.default_config dir in
      f config)

(* The store used to spell the YYYY-MM/DD.jsonl layout out for itself, and it
   read the clock once for the month directory and once more for the day file,
   so a write crossing midnight on the last of a month could land the new
   day's file under the old month's directory (#27143). The layout comes from
   Jsonl_writer now; this pins that it still does. *)
let test_day_file_follows_the_shared_layout () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"agent.joined"
           ~actor:(Activity_graph.entity ~kind:"agent" "claude")
           ~payload:(`Assoc [])
           ());
      let path = Activity_graph.For_testing.current_day_path config in
      check bool "the emitted day file exists" true (Sys.file_exists path);
      let expected =
        (Dated_jsonl.Store.dated_path_now
           (Dated_jsonl.Store.at
              (Workspace_utils.dated_store_root config)
              Activity_events))
          .Dated_jsonl.Store.path
      in
      check string "and Jsonl_writer names the same file" expected path;
      check bool
        "its directory is the one the writer would make"
        true
        (Sys.is_directory (Filename.dirname path)))
;;

let test_emit_and_list_events () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"agent.joined"
           ~actor:(Activity_graph.entity ~kind:"agent" "claude")
           ~subject:(Activity_graph.entity ~kind:"agent" "claude")
           ~tags:[ "agent"; "join" ]
           ~payload:(`Assoc [ ("agent_name", `String "claude") ])
           ());
      ignore
        (Activity_graph.emit config ~kind:"task.created"
           ~actor:(Activity_graph.entity ~kind:"agent" "system")
           ~subject:(Activity_graph.entity ~kind:"task" "task-001")
           ~tags:[ "task"; "create" ]
           ~payload:(`Assoc [ ("title", `String "Investigate drift") ])
           ());
      let events =
        Activity_graph.list_events config ~after_seq:0
          ~limit:10 ~keep:(fun _ -> true) ()
      in
      check int "two events" 2 (List.length events);
      check string "latest kind is task.created" "task.created"
        ((List.hd (List.rev events)).kind);
      let task_only =
        Activity_graph.list_events config
          ~kinds:[ "task.created" ] ~after_seq:0 ~limit:10 ~keep:(fun _ -> true) ()
      in
      check int "task filter" 1 (List.length task_only))

(* [limit] pages the events the caller asked for, so [keep] has to run before
   the cut. Filtering afterwards leaves no value of [limit] that means "this
   agent's newest N": the page fills with whatever the workspace was busy
   doing, and the quiet agent's events fall out of it entirely. The first
   check pins that behaviour; the second pins the filtered read. *)
let test_keep_runs_before_the_page_is_cut () =
  with_config (fun config ->
      let emit_for agent subject =
        ignore
          (Activity_graph.emit config ~kind:"keeper.turn_completed"
             ~actor:(Activity_graph.entity ~kind:"agent" agent)
             ~subject:(Activity_graph.entity ~kind:"log" subject)
             ~payload:(`Assoc [ ("keeper_name", `String agent) ])
             ())
      in
      emit_for "quiet" "quiet-1";
      emit_for "quiet" "quiet-2";
      for i = 1 to 20 do
        emit_for "busy" (Printf.sprintf "busy-%d" i)
      done;
      let is_quiet (e : Activity_graph.event) =
        match e.actor with
        | Some a -> String.equal a.id "quiet"
        | None -> false
      in
      let unfiltered =
        Activity_graph.list_events config ~after_seq:0 ~limit:5
          ~keep:(fun _ -> true) ()
      in
      check int "an unfiltered page of 5 holds none of the quiet agent's events" 0
        (List.length (List.filter is_quiet unfiltered));
      let filtered =
        Activity_graph.list_events config ~after_seq:0 ~limit:5 ~keep:is_quiet ()
      in
      check int "the filtered read returns every match under the limit" 2
        (List.length filtered);
      let bounded =
        Activity_graph.list_events config ~after_seq:0 ~limit:3
          ~keep:(fun e -> not (is_quiet e)) ()
      in
      check int "limit bounds the matches" 3 (List.length bounded))

let test_events_json_derives_ide_context () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-9")
           ~tags:[
             "file:lib/keeper/keeper_tool_ide_runtime.ml:27";
             "task:task-42";
             "board:post-1";
             "comment:comment-7";
             "git:main";
             "log:turn-9";
           ]
           ~payload:
             (`Assoc
                [
                  ("goal_id", `String "goal-ide");
                  ("comment_id", `String "comment-7");
                  ("pr_number", `Int 15035);
                ])
           ());
      let json = Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:10 () in
      let open Yojson.Safe.Util in
      let event =
        match json |> member "events" |> to_list with
        | [ event ] -> event
        | events ->
          fail (Printf.sprintf "expected one event, got %d" (List.length events))
      in
      let context = event |> member "context" in
      check string "context file path" "lib/keeper/keeper_tool_ide_runtime.ml"
        (context |> member "file_path" |> to_string);
      check int "context line" 27 (context |> member "line" |> to_int);
      check string "context goal" "goal-ide"
        (context |> member "goal_id" |> to_string);
      check string "context task" "task-42"
        (context |> member "task_id" |> to_string);
      check string "context board" "post-1"
        (context |> member "board_post_id" |> to_string);
      check string "context comment" "comment-7"
        (context |> member "comment_id" |> to_string);
      check string "context pr" "15035"
        (context |> member "pr_id" |> to_string);
      check string "context git" "main"
        (context |> member "git_ref" |> to_string);
      check string "context log" "turn-9"
        (context |> member "log_id" |> to_string))

let test_events_json_normalizes_ide_context_file_paths () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-payload")
           ~tags:[]
           ~payload:
             (`Assoc
                [
                  ("file_path", `String " lib\\payload.ml ");
                  ("line", `Int 12);
                ])
           ());
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-tag")
           ~tags:[ "file: lib\\tag.ml:27" ]
           ~payload:(`Assoc [])
           ());
      let json = Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:10 () in
      let open Yojson.Safe.Util in
      match json |> member "events" |> to_list with
      | [ payload_event; tag_event ] ->
        let payload_context = payload_event |> member "context" in
        let tag_context = tag_event |> member "context" in
        check string "payload file path normalized" "lib/payload.ml"
          (payload_context |> member "file_path" |> to_string);
        check string "tag file path normalized" "lib/tag.ml"
          (tag_context |> member "file_path" |> to_string);
        check int "tag line kept" 27 (tag_context |> member "line" |> to_int)
      | events ->
        fail (Printf.sprintf "expected two events, got %d" (List.length events)))

let test_events_json_omits_unsafe_ide_context_file_paths () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-absolute")
           ~tags:[]
           ~payload:
             (`Assoc
                [
                  ("file_path", `String "/workspace/lib/payload.ml");
                  ("line", `Int 12);
                ])
           ());
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-drive")
           ~tags:[ "file:C:\\workspace\\lib\\tag.ml:27" ]
           ~payload:(`Assoc [])
           ());
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-traversal")
           ~tags:[ "file:lib/../tag.ml:31" ]
           ~payload:(`Assoc [])
           ());
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-mismatch")
           ~tags:[ "file:/workspace/lib/tag.ml:99" ]
           ~payload:
             (`Assoc
                [
                  ("file_path", `String "lib/payload.ml");
                  ("line", `Int 12);
                ])
           ());
      let json = Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:10 () in
      let open Yojson.Safe.Util in
      match json |> member "events" |> to_list with
      | [ payload_event; drive_event; traversal_event; mismatch_event ] ->
        let file_path_omitted event =
          match event |> member "context" with
          | `Null -> true
          | context -> context |> member "file_path" = `Null
        in
        List.iter
          (fun event ->
            check bool "unsafe file path omitted" true (file_path_omitted event))
          [ payload_event; drive_event; traversal_event ];
        check int "line survives without unsafe payload file path" 12
          (payload_event |> member "context" |> member "line" |> to_int);
        check bool "unsafe tag file line omitted" true
          (drive_event |> member "context" = `Null);
        let mismatch_context = mismatch_event |> member "context" in
        check string "unsafe tag keeps payload file path" "lib/payload.ml"
          (mismatch_context |> member "file_path" |> to_string);
        check int "unsafe tag keeps payload line" 12
          (mismatch_context |> member "line" |> to_int)
      | events ->
        fail
          (Printf.sprintf "expected four events, got %d" (List.length events)))

let test_events_json_ignores_invalid_derived_pr_number () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"keeper" "alpha")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-10")
           ~tags:[]
           ~payload:(`Assoc [ ("pr_number", `Int 0) ])
           ());
      let json = Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:10 () in
      let open Yojson.Safe.Util in
      let event =
        match json |> member "events" |> to_list with
        | [ event ] -> event
        | events ->
          fail (Printf.sprintf "expected one event, got %d" (List.length events))
      in
      let context = event |> member "context" in
      check bool "invalid pr number omitted" true
        (match context with
         | `Null -> true
         | _ -> context |> member "pr_id" |> fun value -> value = `Null))

let test_events_json_exposes_provenance_and_non_stale_latest_seq () =
  with_config (fun config ->
      let first =
        Activity_graph.emit config ~kind:"agent.joined"
          ~actor:(Activity_graph.entity ~kind:"agent" "claude")
          ~subject:(Activity_graph.entity ~kind:"agent" "claude")
          ~payload:(`Assoc [ ("agent_name", `String "claude") ])
          ()
      in
      let second =
        Activity_graph.emit config ~kind:"task.created"
          ~actor:(Activity_graph.entity ~kind:"agent" "system")
          ~subject:(Activity_graph.entity ~kind:"task" "task-activity")
          ~payload:(`Assoc [ ("task_id", `String "task-activity") ])
          ()
      in
      let seq_counter =
        Filename.concat
          (Filename.concat (Workspace_utils.masc_dir config) "activity-events")
          "_seq"
      in
      Fs_compat.save_file seq_counter (string_of_int first.seq);
      let json = Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:10 () in
      let open Yojson.Safe.Util in
      check string "surface" "/api/v1/activity/events"
        (json |> member "dashboard_surface" |> to_string);
      check string "source" "activity_graph_jsonl"
        (json |> member "source" |> to_string);
      check string "retention scope" "activity_events"
        (json |> member "retention" |> member "scope" |> to_string);
      check string "query kind list is empty" "[]"
        (json |> member "query" |> member "kinds" |> Yojson.Safe.to_string);
      check int "next cursor is newest returned event" second.seq
        (json |> member "next_after_seq" |> to_int);
      check int "latest matching seq sees JSONL rows" second.seq
        (json |> member "latest_matching_seq" |> to_int);
      check bool "latest seq does not move behind persisted rows" true
        ((json |> member "latest_seq" |> to_int) >= second.seq))

let test_emit_sanitizes_invalid_utf8_before_persisting () =
  with_config (fun config ->
      Safe_ops.reset_persistence_utf8_repair_stats_for_tests ();
      let replacement = "\xEF\xBF\xBD" in
      ignore
        (Activity_graph.emit config ~kind:"message.broadcast"
           ~actor:(Activity_graph.entity ~kind:"agent" "bad\xffactor")
           ~tags:[ "message"; "bad\xfftag" ]
           ~payload:(`Assoc [ ("content", `String "bad\xffpayload") ])
           ());
      let events =
        Activity_graph.list_events config ~after_seq:0 ~limit:10 ~keep:(fun _ -> true) ()
      in
      let event =
        match events with
        | [ event ] -> event
        | _ -> fail "expected one event"
      in
      let open Yojson.Safe.Util in
      check string "actor id repaired on write"
        ("bad" ^ replacement ^ "actor")
        (match event.actor with
         | Some actor -> actor.id
         | None -> fail "expected actor");
      check string "tag repaired on write"
        ("bad" ^ replacement ^ "tag")
        (match event.tags with
         | _ :: tag :: _ -> tag
         | tags ->
             fail
               (Printf.sprintf "expected second tag, got %d"
                  (List.length tags)));
      check string "payload repaired on write"
        ("bad" ^ replacement ^ "payload")
        (event.payload |> member "content" |> to_string);
      let stats = Safe_ops.persistence_utf8_repair_stats () in
      check int "read path did not repair activity graph row" 0
        stats.repaired_reads)

let test_read_self_heals_historic_invalid_utf8_event_file () =
  with_config (fun config ->
      Safe_ops.reset_persistence_utf8_repair_stats_for_tests ();
      let root = Filename.concat (Workspace_utils.masc_dir config) "activity-events" in
      let month_dir = Filename.concat root "2000-01" in
      Unix.mkdir root 0o755;
      Unix.mkdir month_dir 0o755;
      let event_path = Filename.concat month_dir "01.jsonl" in
      let raw_line =
        "{\"seq\":1,\"ts_ms\":1,\"ts_iso\":\"2000-01-01T00:00:00Z\",\
         \"kind\":\"message.broadcast\",\
         \"payload\":{\"content\":\"bad\xffpayload\"},\"tags\":[]}\n"
      in
      Fs_compat.save_file event_path raw_line;
      check bool "fixture starts invalid" false
        (String.is_valid_utf_8 (Fs_compat.load_file event_path));
      let events = Activity_graph.list_events config ~after_seq:0 ~limit:10 ~keep:(fun _ -> true) () in
      let event =
        match events with
        | [ event ] -> event
        | events ->
            fail
              (Printf.sprintf "expected one event, got %d"
                 (List.length events))
      in
      let open Yojson.Safe.Util in
      let replacement = "\xEF\xBF\xBD" in
      check string "payload repaired on read" ("bad" ^ replacement ^ "payload")
        (event.payload |> member "content" |> to_string);
      let stats_after_first = Safe_ops.persistence_utf8_repair_stats () in
      check int "file repair counted once" 1 stats_after_first.repaired_reads;
      check bool "backing file rewritten valid" true
        (String.is_valid_utf_8 (Fs_compat.load_file event_path));
      ignore (Activity_graph.list_events config ~after_seq:0 ~limit:10 ~keep:(fun _ -> true) ());
      let stats_after_second = Safe_ops.persistence_utf8_repair_stats () in
      check int "second read does not repair again" 1
        stats_after_second.repaired_reads)

let test_filtered_client_receives_matching_events () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_config (fun config ->
      let received = ref [] in
      let push frame = received := frame :: !received in
      let _client_id =
        Activity_graph.register "activity-test" ~push ~last_seq:0
          ~kind_filters:[ "task.created" ] ()
      in
      ignore
        (Activity_graph.emit config ~kind:"task.created"
           ~actor:(Activity_graph.entity ~kind:"agent" "system")
           ~subject:(Activity_graph.entity ~kind:"task" "task-101")
           ~tags:[ "task"; "create" ]
           ~payload:(`Assoc [ ("title", `String "Match me") ])
           ());
      ignore
        (Activity_graph.emit config           ~kind:"message.broadcast"
           ~actor:(Activity_graph.entity ~kind:"agent" "system")
           ~tags:[ "message"; "broadcast" ]
           ~payload:(`Assoc [ ("content", `String "ignore") ])
           ());
      Activity_graph.unregister "activity-test";
      check int "only matching frame delivered" 1 (List.length !received))

(* ── P0-4 current-day incremental parse cache (masc perf root-cause
   report 2026-07-15, item (1)) ──────────────────────────────────── *)

let emit_n config n =
  for i = 1 to n do
    ignore
      (Activity_graph.emit config ~kind:"message.broadcast"
         ~actor:(Activity_graph.entity ~kind:"agent" "claude")
         ~payload:(`Assoc [ ("seq_hint", `Int i) ])
         ())
  done

(* Strips the wall-clock [generated_at_iso] field so two [json_response]
   calls made moments apart can be compared for structural equality. *)
let strip_generated_at_iso json =
  match json with
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (k, v) ->
           if String.equal k "generated_at_iso" || String.equal k "generated_at"
           then (k, `Null)
           else (k, v))
         fields)
  | other -> other

(* The gauge exists so an operator reads the cache instead of estimating it
   from RSS, so what has to hold is that the number follows the cache. A
   fixture day file from the past is what puts anything in the past-day cache
   at all: today's file belongs to the current-day cache. *)
(* Several dated files with globally ascending seq, which is the shape the
   store has: [emit] bumps seq under the same lock that appends the line, so
   a later file never holds a smaller seq than an earlier one. *)
let write_dated_file config ~day ~seq_from ~lines =
  let root =
    Filename.concat (Workspace_utils.masc_dir config) Activity_graph.store_dirname
  in
  let dir = Filename.concat root "2020-01" in
  let rec mkdir_p path =
    if not (Sys.file_exists path)
    then (
      mkdir_p (Filename.dirname path);
      try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  mkdir_p dir;
  let path = Filename.concat dir (Printf.sprintf "%02d.jsonl" day) in
  let oc = open_out path in
  for i = 0 to lines - 1 do
    Printf.fprintf oc
      {|{"seq":%d,"ts_ms":1577923200000,"ts_iso":"2020-01-%02dT00:00:00Z","workspace_id":"default","kind":"test.fixture","actor":{"kind":"agent","id":"fixture"},"subject":{"kind":"tool","id":"fixture"},"payload":{}}|}
      (seq_from + i) day;
    output_char oc '\n'
  done;
  close_out oc;
  path
;;

let seqs_of_json json =
  json
  |> Yojson.Safe.Util.member "events"
  |> Yojson.Safe.Util.to_list
  |> List.filter_map (fun e ->
    match Yojson.Safe.Util.member "seq" e with `Int seq -> Some seq | _ -> None)
;;

let write_past_day_file config ~lines =
  let root = Filename.concat (Workspace_utils.masc_dir config) Activity_graph.store_dirname in
  let dir = Filename.concat root "2020-01" in
  let rec mkdir_p path =
    if not (Sys.file_exists path)
    then (
      mkdir_p (Filename.dirname path);
      try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  mkdir_p dir;
  let path = Filename.concat dir "02.jsonl" in
  let oc = open_out path in
  for i = 1 to lines do
    Printf.fprintf oc
      {|{"seq":%d,"ts_ms":1577923200000,"ts_iso":"2020-01-02T00:00:00Z","workspace_id":"default","kind":"test.fixture","actor":{"kind":"agent","id":"fixture"},"subject":{"kind":"tool","id":"fixture"},"payload":{}}|}
      i;
    output_char oc '\n'
  done;
  close_out oc;
  path
;;

let test_cache_stats_follow_the_cache () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      let empty = Activity_graph.cache_stats () in
      check int "a cleared cache holds no files" 0 empty.Activity_graph.past_day_files;
      check int "and no records" 0 empty.Activity_graph.past_day_records;
      let _ = write_past_day_file config ~lines:7 in
      (* Reading is what populates it; the stats are a read, not a trigger. *)
      ignore
        (Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) ());
      let warm = Activity_graph.cache_stats () in
      check int "the past day file is held" 1 warm.Activity_graph.past_day_files;
      check int "and its records are counted" 7 warm.Activity_graph.past_day_records;
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      let cleared = Activity_graph.cache_stats () in
      check int "clearing the cache clears the count" 0 cleared.Activity_graph.past_day_files)
;;

(* [read_all_events] and [read_recent_events] hold the workspace cache lock
   while they stat and read the event files through Eio, so the reading fiber
   suspends inside the lock. With a [Stdlib.Mutex] the next fiber of the domain
   to take it raised "Mutex.lock: Resource deadlock avoided" instead of
   waiting; the 30 s cache gauge did so in production on 2026-10-25. Each
   caller below runs as its own fiber, and the first one to start suspends in
   its read, so the others start while it holds the lock. *)
let run_colliding callers =
  let order = ref [] in
  Eio.Fiber.List.iter
    (fun (name, work) ->
      order := (name ^ " asks") :: !order;
      work ();
      order := (name ^ " served") :: !order)
    callers;
  List.rev !order
;;

(* Without this a read that never suspended would serve its caller before the
   next one started, and the cases below would pass without testing anything. *)
let check_every_caller_asked_before_any_was_served ~callers order =
  let first_served =
    List.find_index (fun event -> String.ends_with ~suffix:" served" event) order
  in
  check (option int) "every caller asked before any was served" (Some callers)
    first_served
;;

(* An emit takes its number and writes its line on a system thread, so emits
   that run at once are kept apart by the store's lock alone. *)
let test_concurrent_emits_number_each_event_once () =
  with_config (fun config ->
      let numbers = List.init 20 succ in
      let emitted =
        Eio.Fiber.List.map
          (fun hint ->
            (Activity_graph.emit config ~kind:"message.broadcast"
               ~payload:(`Assoc [ ("seq_hint", `Int hint) ])
               ())
              .Activity_graph.seq)
          numbers
      in
      check (list int) "each event has a number of its own" numbers
        (List.sort Int.compare emitted);
      check (list int) "and the log holds them in that order" numbers
        (List.map
           (fun event -> event.Activity_graph.seq)
           (Activity_graph.list_events config ~after_seq:0 ~limit:100
              ~keep:(fun _ -> true) ())))
;;

(* The counter only repeats what the rows say. An event numbered below them is
   one no reader looks for. *)
let test_a_lost_counter_continues_above_the_stored_rows () =
  with_config (fun config ->
      let counter =
        Filename.concat
          (Filename.concat (Workspace_utils.masc_dir config) Activity_graph.store_dirname)
          "_seq"
      in
      let emitted_seq () =
        (Activity_graph.emit config ~kind:"message.broadcast" ~payload:(`Assoc []) ())
          .Activity_graph.seq
      in
      check int "the first event" 1 (emitted_seq ());
      check int "the second event" 2 (emitted_seq ());
      Sys.remove counter;
      check int "after the counter is gone" 3 (emitted_seq ());
      Fs_compat.save_file counter "not a number";
      check int "after the counter lost its number" 4 (emitted_seq ());
      Sys.remove counter;
      (* A link to itself does not open, not even for a superuser. *)
      Unix.symlink counter counter;
      (match emitted_seq () with
       | seq -> fail (Printf.sprintf "event %d was written without reading the counter" seq)
       | exception Sys_error _ -> ());
      Sys.remove counter;
      check int "the refused event left no row" 5 (emitted_seq ()))
;;

let test_cache_gauge_waits_for_a_suspended_read () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      let _ = write_past_day_file config ~lines:7 in
      emit_n config 3;
      let events = ref [] in
      let stats = ref None in
      let order =
        run_colliding
          [ ( "reader"
            , fun () ->
                events :=
                  Activity_graph.list_events config ~after_seq:0 ~limit:100
                    ~keep:(fun _ -> true) () )
          ; "gauge", (fun () -> stats := Some (Activity_graph.cache_stats ()))
          ]
      in
      check_every_caller_asked_before_any_was_served ~callers:2 order;
      check int "the reader saw the past and the current events" 10
        (List.length !events);
      match !stats with
      | None -> fail "the gauge was not served"
      | Some stats ->
        check int "the gauge waited and saw the past day file" 1
          stats.Activity_graph.past_day_files;
        check int "and its records" 7 stats.Activity_graph.past_day_records)
;;

let test_readers_of_one_workspace_wait_for_each_other () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      Activity_graph.For_testing.reset_line_count_cache_for_testing ();
      let _ = write_past_day_file config ~lines:7 in
      emit_n config 3;
      let filtered = ref [] in
      let page_count = ref (-1) in
      let order =
        run_colliding
          [ ( "filtered"
            , fun () ->
                filtered :=
                  Activity_graph.list_events config ~after_seq:0 ~limit:100
                    ~keep:(fun _ -> true) () )
          ; ( "unfiltered"
            , fun () ->
                let json =
                  Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:100 ()
                in
                page_count := Yojson.Safe.Util.(member "count" json |> to_int) )
          ; "gauge", (fun () -> ignore (Activity_graph.cache_stats ()))
          ]
      in
      check_every_caller_asked_before_any_was_served ~callers:3 order;
      check int "the filtered reader saw every event" 10 (List.length !filtered);
      check int "the unfiltered page saw every event" 10 !page_count)
;;

let test_current_day_cache_rebuilds_once_per_fingerprint () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 10;
      let first = Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) () in
      check int "first read sees 10 events" 10 (List.length first);
      check int "cold miss builds once" 1
        (Activity_graph.For_testing.current_day_rebuild_count ());
      emit_n config 5;
      let second = Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) () in
      check int "second read sees all 15 events" 15 (List.length second);
      (* The file grew, so the fingerprint moved -- but the bytes before it
         did not, and re-reading them was the largest allocation source in an
         idle server. The five new lines are read; the ten old ones are not. *)
      check int "an append does not rebuild the file" 1
        (Activity_graph.For_testing.current_day_rebuild_count ());
      check int "it is read as an append" 1
        (Activity_graph.For_testing.current_day_append_count ());
      ignore
        (Activity_graph.list_events config ~after_seq:0 ~limit:100
           ~keep:(fun _ -> true) ());
      check int "an unchanged file reuses the cache outright" 1
        (Activity_graph.For_testing.current_day_rebuild_count ());
      check int "and does not read it as an append either" 1
        (Activity_graph.For_testing.current_day_append_count ()))

(* The aggregate is keyed on every file including today's, and today's grows
   on nearly every tick, so an append misses it. What must NOT happen on that
   miss is re-sorting the whole retained history: the past files did not move.
   On the live store 2026-08-29 that history was 440,068 events against 6,072
   in the current day, and every miss re-sorted all of them for a page of
   500. *)
let test_append_reuses_the_past_day_merge () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      let past_lines = write_past_day_file config ~lines:5 in
      ignore past_lines;
      emit_n config 3;
      let first =
        Activity_graph.list_events config ~after_seq:0 ~limit:100
          ~keep:(fun _ -> true) ()
      in
      check int "first read sees both days" 8 (List.length first);
      check int "the past merge is built once" 1
        (Activity_graph.For_testing.past_merged_rebuild_count ());
      emit_n config 2;
      let second =
        Activity_graph.list_events config ~after_seq:0 ~limit:100
          ~keep:(fun _ -> true) ()
      in
      check int "the append is visible" 10 (List.length second);
      check bool "the aggregate was rebuilt" true
        (Activity_graph.For_testing.all_events_rebuild_count () >= 2);
      check int "but the past merge was not" 1
        (Activity_graph.For_testing.past_merged_rebuild_count ());
      let seqs = List.map (fun (e : Activity_graph.event) -> e.seq) second in
      check (list int) "and the merge stays seq-ordered"
        (List.sort Int.compare seqs) seqs)
;;

(* The reuse is keyed on the past files' own signature, so a new past file
   has to rebuild it -- otherwise the split would serve a stale history. *)
let test_a_new_past_file_rebuilds_the_merge () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 2;
      ignore
        (Activity_graph.list_events config ~after_seq:0 ~limit:100
           ~keep:(fun _ -> true) ());
      let before = Activity_graph.For_testing.past_merged_rebuild_count () in
      ignore (write_past_day_file config ~lines:4);
      let after_write =
        Activity_graph.list_events config ~after_seq:0 ~limit:100
          ~keep:(fun _ -> true) ()
      in
      check int "the new past file is visible" 6 (List.length after_write);
      check bool "and the past merge was rebuilt for it" true
        (Activity_graph.For_testing.past_merged_rebuild_count () > before))
;;


(* Skipping the filter must not change what comes back. The unfiltered page is
   the same events, in the same order, as the one a trivially-true [keep]
   produces. *)
let test_unfiltered_and_trivially_filtered_pages_agree () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 40;
      let filtered =
        Activity_graph.list_events config ~after_seq:0 ~limit:12
          ~keep:(fun _ -> true) ()
      in
      let unfiltered =
        Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:12 ()
        |> Yojson.Safe.Util.member "events"
        |> Yojson.Safe.Util.to_list
        |> List.filter_map (fun e ->
          match Yojson.Safe.Util.member "seq" e with
          | `Int seq -> Some seq
          | _ -> None)
      in
      check (list int) "same seqs in the same order"
        (List.map (fun (e : Activity_graph.event) -> e.seq) filtered)
        unfiltered)
;;


(* The unfiltered read walks newest-first and stops once the page is covered,
   so the older files are never parsed. That is the whole point: on the live
   store the first read after a restart parsed 440,068 events to serve a page
   of 500, and the heavy-refresh warning landed once per boot at ~2,900MB
   (8 consecutive boots, 2026-08-29/30). The parse cache holds one entry per
   parsed past-day file, so its size is the assertion. *)
let test_unfiltered_read_parses_only_the_newest_files () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      Activity_graph.For_testing.reset_line_count_cache_for_testing ();
      ignore (write_dated_file config ~day:2 ~seq_from:1 ~lines:20);
      ignore (write_dated_file config ~day:3 ~seq_from:21 ~lines:20);
      ignore (write_dated_file config ~day:4 ~seq_from:41 ~lines:20);
      ignore (write_dated_file config ~day:5 ~seq_from:61 ~lines:20);
      let json = Activity_graph.recent_json_response config ~keep:(fun _ -> true) ~raw_limit:5 () in
      check (list int) "the page is the newest five" [ 76; 77; 78; 79; 80 ]
        (seqs_of_json json);
      let stats = Activity_graph.cache_stats () in
      (* Newest file covers the page; one more is read as the ordering
         margin. The two oldest must stay untouched. *)
      check bool
        (Printf.sprintf "only the newest files are parsed (past_day_files=%d of 4)"
           stats.Activity_graph.past_day_files)
        true
        (stats.Activity_graph.past_day_files <= 2))
;;

(* An explicit history query has exact filtered totals, unlike the bounded
   recent candidate window. *)
let test_explicit_history_total_counts_the_whole_store () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      Activity_graph.For_testing.reset_line_count_cache_for_testing ();
      ignore (write_dated_file config ~day:2 ~seq_from:1 ~lines:30);
      ignore (write_dated_file config ~day:3 ~seq_from:31 ~lines:30);
      let json = Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:5 () in
      let total =
        json |> Yojson.Safe.Util.member "total_matching_events"
      in
      check (option int) "total is every event in the store" (Some 60)
        (match total with `Int n -> Some n | _ -> None);
      let filtered =
        Activity_graph.list_events config ~after_seq:0 ~limit:5
          ~keep:(fun _ -> true) ()
      in
      check (list int) "and the page matches the filtered path exactly"
        (List.map (fun (e : Activity_graph.event) -> e.seq) filtered)
        (seqs_of_json json))
;;

(* A page larger than the store must still return everything, in order, and
   not trip on running out of files. *)
let test_unfiltered_page_larger_than_the_store () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      Activity_graph.For_testing.reset_line_count_cache_for_testing ();
      ignore (write_dated_file config ~day:2 ~seq_from:1 ~lines:3);
      ignore (write_dated_file config ~day:3 ~seq_from:4 ~lines:3);
      let json = Activity_graph.recent_json_response config ~keep:(fun _ -> true) ~raw_limit:100 () in
      check (list int) "every event, ascending" [ 1; 2; 3; 4; 5; 6 ]
        (seqs_of_json json))
;;

(* An unfiltered read covers only the files of its page and builds no
   aggregate of the whole retained store. A filtered read still builds it,
   because a kind or a keep predicate can match an event of any age. This pins
   both halves. *)
let test_unfiltered_events_read_builds_no_aggregate () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 10;
      ignore (Activity_graph.recent_json_response config ~keep:(fun _ -> true) ~raw_limit:1000 ());
      check int "unfiltered projections build no aggregate" 0
        (Activity_graph.For_testing.all_events_rebuild_count ());
      ignore
        (Activity_graph.list_events config ~after_seq:0 ~limit:1000
           ~keep:(fun _ -> true) ());
      check int "a filtered read still builds it" 1
        (Activity_graph.For_testing.all_events_rebuild_count ()))

let test_same_size_rewrite_invalidates_current_day_cache () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 1;
      ignore
        (Activity_graph.list_events config ~after_seq:0 ~limit:100
           ~keep:(fun _ -> true) ());
      let path = Activity_graph.For_testing.current_day_path config in
      let content = Fs_compat.load_file path in
      let needle = "\"seq_hint\":1" in
      let rec find i =
        if i + String.length needle > String.length content
        then Alcotest.fail "fixture payload marker missing"
        else if String.sub content i (String.length needle) = needle
        then i
        else find (i + 1)
      in
      let bytes = Bytes.of_string content in
      Bytes.set bytes (find 0 + String.length needle - 1) '9';
      Fs_compat.save_file path (Bytes.to_string bytes);
      let rewritten =
        Activity_graph.list_events config ~after_seq:0 ~limit:100
          ~keep:(fun _ -> true) ()
      in
      match rewritten with
      | [ event ] ->
        check int "same-size rewrite is reparsed" 9
          (event.Activity_graph.payload
           |> Yojson.Safe.Util.member "seq_hint"
           |> Yojson.Safe.Util.to_int)
      | events -> failf "expected one rewritten event, got %d" (List.length events))

let test_truncate_regrow_is_not_treated_as_append () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 1;
      ignore
        (Activity_graph.list_events config ~after_seq:0 ~limit:100
           ~keep:(fun _ -> true) ());
      let path = Activity_graph.For_testing.current_day_path config in
      let raw_line seq =
        Printf.sprintf
          "{\"seq\":%d,\"ts_ms\":%d,\"ts_iso\":\"2026-01-01T00:00:00Z\",\
           \"kind\":\"message.broadcast\",\"payload\":{},\"tags\":[]}\n"
          seq seq
      in
      Fs_compat.save_file path (raw_line 7 ^ raw_line 8);
      let rewritten =
        Activity_graph.list_events config ~after_seq:0 ~limit:100
          ~keep:(fun _ -> true) ()
      in
      check (list int) "replacement rows only" [ 7; 8 ]
        (List.map (fun event -> event.Activity_graph.seq) rewritten))

let test_aggregate_cache_retains_multiple_workspaces () =
  with_config (fun first ->
      with_config (fun second ->
        Activity_graph.For_testing.reset_current_day_cache_for_testing ();
        emit_n first 1;
        emit_n second 1;
        let read config =
          ignore
            (Activity_graph.list_events config ~after_seq:0 ~limit:100
               ~keep:(fun _ -> true) ())
        in
        read first;
        read second;
        check int "two roots each build once" 2
          (Activity_graph.For_testing.all_events_rebuild_count ());
        read first;
        check int "second root does not evict first" 2
          (Activity_graph.For_testing.all_events_rebuild_count ())))

let test_workspace_parse_caches_do_not_evict_each_other () =
  with_config (fun first ->
      with_config (fun second ->
        Activity_graph.For_testing.reset_current_day_cache_for_testing ();
        emit_n first 3;
        emit_n second 3;
        let read config =
          ignore
            (Activity_graph.list_events config ~after_seq:0 ~limit:100
               ~keep:(fun _ -> true) ())
        in
        read first;
        read second;
        read first;
        check int "first workspace parse cache survives second root" 2
          (Activity_graph.For_testing.current_day_rebuild_count ())))

let test_workspace_aggregate_cache_uses_lru_at_capacity () =
  Activity_graph.For_testing.reset_current_day_cache_for_testing ();
  for i = 0 to 15 do
    Activity_graph.For_testing.touch_workspace_cache (Printf.sprintf "root-%02d" i)
  done;
  Activity_graph.For_testing.touch_workspace_cache "root-00";
  Activity_graph.For_testing.touch_workspace_cache "root-16";
  check int "cache stays bounded" 16
    (Activity_graph.For_testing.workspace_cache_count ());
  check bool "recent root retained" true
    (Activity_graph.For_testing.workspace_cache_mem "root-00");
  check bool "least recently used root evicted" false
    (Activity_graph.For_testing.workspace_cache_mem "root-01");
  check bool "new root admitted" true
    (Activity_graph.For_testing.workspace_cache_mem "root-16")

let test_current_day_cache_matches_uncached_golden () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 4;
      ignore (Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:100 ());
      (* Grow behind the now-warm cache so the next read exercises the
         incremental delta-fold path, not a cold full parse. *)
      emit_n config 3;
      let incremental =
        Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:100 ()
        |> strip_generated_at_iso
      in
      (* Force the reference path: an empty cache means the very next
         read is a full, repair-aware [parse_events_from_file] call. *)
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      let uncached =
        Activity_graph.json_response config ~keep:(fun _ -> true) ~after_seq:0 ~limit:100 ()
        |> strip_generated_at_iso
      in
      check string "incremental path output matches full-reparse reference"
        (Yojson.Safe.to_string uncached) (Yojson.Safe.to_string incremental))

let test_current_day_cache_rescans_from_zero_on_truncation () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_current_day_cache_for_testing ();
      emit_n config 6;
      let baseline = Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) () in
      check int "baseline has 6 events" 6 (List.length baseline);
      (* Simulate rotation/truncation: rewrite the current-day file
         smaller than the cached boundary. *)
      let path = Activity_graph.For_testing.current_day_path config in
      let raw_line seq =
        Printf.sprintf
          "{\"seq\":%d,\"ts_ms\":%d,\"ts_iso\":\"2026-01-01T00:00:00Z\",\
           \"kind\":\"message.broadcast\",\
           \"payload\":{},\"tags\":[]}\n"
          seq seq
      in
      Fs_compat.save_file path (raw_line 1 ^ raw_line 2);
      let after_truncate = Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) () in
      check int "truncated file rescanned from zero, not merged with stale cache"
        2 (List.length after_truncate))

let test_past_day_cache_evicts_entries_for_deleted_files () =
  with_config (fun config ->
      Activity_graph.For_testing.reset_past_day_cache_for_testing ();
      let baseline_count = Activity_graph.For_testing.past_day_cache_entry_count () in
      let root = Filename.concat (Workspace_utils.masc_dir config) "activity-events" in
      let month_dir = Filename.concat root "2000-01" in
      Unix.mkdir root 0o755;
      Unix.mkdir month_dir 0o755;
      let day_path = Filename.concat month_dir "01.jsonl" in
      Fs_compat.save_file day_path
        "{\"seq\":1,\"ts_ms\":1,\"ts_iso\":\"2000-01-01T00:00:00Z\",\
         \"kind\":\"message.broadcast\",\
         \"payload\":{},\"tags\":[]}\n";
      ignore (Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) ());
      check bool "past-day file is now cached" true
        (Activity_graph.For_testing.past_day_cache_entry_count () > baseline_count);
      Sys.remove day_path;
      Unix.rmdir month_dir;
      ignore (Activity_graph.list_events config ~after_seq:0 ~limit:100 ~keep:(fun _ -> true) ());
      check int "cache entry evicted once the backing file is gone"
        baseline_count (Activity_graph.For_testing.past_day_cache_entry_count ()))

let test_recent_public_window_stays_bounded_and_reports_unknown_totals () =
  with_config (fun config ->
    Activity_graph.For_testing.reset_current_day_cache_for_testing ();
    Activity_graph.For_testing.reset_past_day_cache_for_testing ();
    List.iteri (fun index day ->
      ignore (write_dated_file config ~day ~seq_from:(index * 500 + 1) ~lines:500))
      [ 2; 3; 4; 5 ];
    let keep (event : Activity_graph.event) = event.seq mod 2 = 0 in
    let projected = Activity_graph.recent_json_response config ~raw_limit:1000 ~keep () in
    check int "only the public half of the newest raw 1000 is returned" 500
      Yojson.Safe.Util.(projected |> member "count" |> to_int);
    check (list int) "filter stays within the raw candidate window"
      (List.init 500 (fun index -> 1002 + index * 2))
      (seqs_of_json projected);
    check string "bounded coverage is explicit" "recent_window"
      Yojson.Safe.Util.(projected |> member "coverage" |> to_string);
    check string "whole-history total is unknown" "null"
      (Yojson.Safe.to_string (Yojson.Safe.Util.member "total_matching_events" projected));
    check bool "latest matching metadata is unknown" true
      Yojson.Safe.Util.(member "latest_matching_seq" projected = `Null);
    check int "default did not build the full-history aggregate" 0
      (Activity_graph.For_testing.all_events_rebuild_count ());
    check bool "oldest file was not parsed" true
      ((Activity_graph.cache_stats ()).past_day_files < 4);
    let outside = Activity_graph.recent_json_response config ~raw_limit:1000
      ~keep:(fun event -> event.Activity_graph.seq <= 20) () in
    check int "authorized rows outside the candidate window are not promised" 0
      Yojson.Safe.Util.(outside |> member "count" |> to_int))

let test_explicit_history_keep_filters_totals_and_latest () =
  with_config (fun config ->
    emit_n config 10;
    let json = Activity_graph.json_response config ~after_seq:0 ~limit:1
      ~keep:(fun event -> event.Activity_graph.seq <= 2) () in
    check (list int) "keep runs before tail paging" [2] (seqs_of_json json);
    check int "exact total counts only allowed history" 2
      Yojson.Safe.Util.(json |> member "total_matching_events" |> to_int);
    check int "latest matching seq belongs only to allowed history" 2
      Yojson.Safe.Util.(json |> member "latest_matching_seq" |> to_int))
;;

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  run "Activity Graph"
    [
      ( "core",
        [
          test_case "day file follows the shared layout" `Quick
            test_day_file_follows_the_shared_layout;
          test_case "emit and list events" `Quick test_emit_and_list_events;
          test_case "events json derives IDE context" `Quick
            test_events_json_derives_ide_context;
          test_case "events json normalizes IDE context file paths" `Quick
            test_events_json_normalizes_ide_context_file_paths;
          test_case "events json omits unsafe IDE context file paths" `Quick
            test_events_json_omits_unsafe_ide_context_file_paths;
          test_case "events json ignores invalid derived PR number" `Quick
            test_events_json_ignores_invalid_derived_pr_number;
          test_case "events json exposes provenance and non-stale latest seq"
            `Quick test_events_json_exposes_provenance_and_non_stale_latest_seq;
          test_case "emit sanitizes invalid utf8 before persisting" `Quick
            test_emit_sanitizes_invalid_utf8_before_persisting;
          test_case "read self-heals historic invalid utf8 event file" `Quick
            test_read_self_heals_historic_invalid_utf8_event_file;
          test_case "filtered client receives matching events" `Quick
            test_filtered_client_receives_matching_events;
        ] );
      ( "current_day_cache",
        [
          test_case "current-day cache rebuilds once per fingerprint" `Quick
            test_current_day_cache_rebuilds_once_per_fingerprint;
          Alcotest.test_case "unfiltered events read builds no aggregate"
            `Quick test_unfiltered_events_read_builds_no_aggregate;
          test_case "append reuses the past-day merge" `Quick
            test_append_reuses_the_past_day_merge;
          test_case "a new past file rebuilds the merge" `Quick
            test_a_new_past_file_rebuilds_the_merge;
          test_case "recent public window stays bounded with unknown totals" `Quick
            test_recent_public_window_stays_bounded_and_reports_unknown_totals;
          test_case "explicit history keep filters totals and latest metadata" `Quick
            test_explicit_history_keep_filters_totals_and_latest;
          test_case "unfiltered and trivially filtered pages agree" `Quick
            test_unfiltered_and_trivially_filtered_pages_agree;
          test_case "unfiltered read parses only the newest files" `Quick
            test_unfiltered_read_parses_only_the_newest_files;
          test_case "explicit history total counts the whole store" `Quick
            test_explicit_history_total_counts_the_whole_store;
          test_case "unfiltered page larger than the store" `Quick
            test_unfiltered_page_larger_than_the_store;
          Alcotest.test_case "same-size rewrite invalidates cache" `Quick
            test_same_size_rewrite_invalidates_current_day_cache;
          Alcotest.test_case "truncate-regrow is not append" `Quick
            test_truncate_regrow_is_not_treated_as_append;
          Alcotest.test_case "aggregate cache retains multiple workspaces"
            `Quick test_aggregate_cache_retains_multiple_workspaces;
          Alcotest.test_case "workspace parse caches are isolated" `Quick
            test_workspace_parse_caches_do_not_evict_each_other;
          Alcotest.test_case "workspace aggregate cache uses bounded lru" `Quick
            test_workspace_aggregate_cache_uses_lru_at_capacity;
          test_case "cache_stats follow the cache" `Quick
            test_cache_stats_follow_the_cache;
          test_case "concurrent emits number each event once" `Quick
            test_concurrent_emits_number_each_event_once;
          test_case "a lost counter continues above the stored rows" `Quick
            test_a_lost_counter_continues_above_the_stored_rows;
          test_case "the cache gauge waits for a suspended read" `Quick
            test_cache_gauge_waits_for_a_suspended_read;
          test_case "readers of one workspace wait for each other" `Quick
            test_readers_of_one_workspace_wait_for_each_other;
          test_case "incremental path output matches full-reparse reference"
            `Quick test_current_day_cache_matches_uncached_golden;
          test_case "truncated file rescans from zero" `Quick
            test_current_day_cache_rescans_from_zero_on_truncation;
          test_case "past-day cache evicts entries for deleted files" `Quick
            test_past_day_cache_evicts_entries_for_deleted_files;
          test_case "keep runs before the page is cut" `Quick
            test_keep_runs_before_the_page_is_cut;
        ] );
    ]
