open Alcotest

let with_config f =
  let dir = Filename.temp_dir "masc_activity_graph" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () -> f (Masc.Workspace.default_config dir))

let newest config ~limit =
  Masc_test_deps.newest_activity config ~limit ~keep:(fun _ -> true)

let stored_json config =
  List.map Activity_graph.event_to_yojson (newest config ~limit:10)

let store_dir config =
  Dated_jsonl.Store.dir
    (Dated_jsonl.Store.at (Workspace_utils.dated_store_root config) Activity_events)

let seqs = List.map (fun (event : Activity_graph.event) -> event.seq)

let day_path config ~day =
  let month = Filename.concat (store_dir config) "2020-01" in
  Fs_compat.mkdir_p month;
  Filename.concat month (Printf.sprintf "%02d.jsonl" day)

let row ~seq ~at =
  Printf.sprintf
    {|{"seq":%d,"ts_ms":%d,"ts_iso":"2020-01-01T00:00:00Z","kind":"test.fixture","actor":null,"subject":null,"payload":{},"tags":[]}|}
    seq (at * 1000)

let write_day config ~day rows =
  Fs_compat.save_file (day_path config ~day) (String.concat "" (List.map (fun r -> r ^ "\n") rows))

(* A day a read must not open: opening it is an error. *)
let write_day_that_does_not_open config ~day = Fs_compat.mkdir_p (day_path config ~day)

let test_emitted_events_are_read_back_in_order () =
  with_config (fun config ->
      let emit kind =
        ignore
          (Activity_graph.emit config ~kind
             ~actor:(Activity_graph.entity ~kind:"agent" "claude")
             ~payload:(`Assoc [])
             ())
      in
      emit "agent.joined";
      emit "task.created";
      check (list string) "oldest first" [ "agent.joined"; "task.created" ]
        (List.map
           (fun (event : Activity_graph.event) -> event.kind)
           (newest config ~limit:10)))

(* [limit] counts accepted events: a quiet agent's own are found behind any
   number of a busy one's. *)
let test_the_limit_counts_accepted_events () =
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
      check int "the newest 5 events hold none of the quiet agent's" 0
        (List.length (List.filter is_quiet (newest config ~limit:5)));
      check int "a read for that agent finds them behind the others" 2
        (List.length (Masc_test_deps.newest_activity config ~limit:5 ~keep:is_quiet));
      check int "the limit counts accepted events" 3
        (List.length
           (Masc_test_deps.newest_activity config ~limit:3
              ~keep:(fun e -> not (is_quiet e)))))

let test_a_read_opens_only_the_days_it_needs () =
  with_config (fun config ->
      write_day_that_does_not_open config ~day:2;
      write_day config ~day:3 [ row ~seq:1 ~at:100; row ~seq:2 ~at:200 ];
      write_day config ~day:4 [ row ~seq:3 ~at:300 ];
      check (list int) "the newest three, across two days" [ 1; 2; 3 ]
        (seqs (newest config ~limit:3));
      check (list int) "none older than the time asked" [ 2; 3 ]
        (match Activity_graph.newest config ~since:200. ~limit:10 ~keep:(fun _ -> true) () with
         | Ok read -> seqs read.events
         | Error error -> fail (Dated_jsonl.read_error_to_string error));
      match Activity_graph.newest config ~limit:4 ~keep:(fun _ -> true) () with
      | Error (Dated_jsonl.Non_regular_file { path; kind = Directory }) ->
        check string "the day it could not read" (day_path config ~day:2) path
      | Error error -> fail (Dated_jsonl.read_error_to_string error)
      | Ok read -> failf "%d events and no word of the unread day" (List.length read.events))

let test_rows_that_are_not_events_are_counted () =
  with_config (fun config ->
      write_day config ~day:2
        [ row ~seq:1 ~at:100; "{ half a row"; {|{"seq":2}|}; row ~seq:3 ~at:300 ];
      match Activity_graph.newest config ~limit:10 ~keep:(fun _ -> true) () with
      | Ok read ->
        check (list int) "the events around them" [ 1; 3 ] (seqs read.events);
        check int "the two rows" 2 read.unreadable_rows
      | Error error -> fail (Dated_jsonl.read_error_to_string error))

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
      let open Yojson.Safe.Util in
      let event =
        match stored_json config with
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
      let open Yojson.Safe.Util in
      match stored_json config with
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
      let open Yojson.Safe.Util in
      match stored_json config with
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
      let open Yojson.Safe.Util in
      let event =
        match stored_json config with
        | [ event ] -> event
        | events ->
          fail (Printf.sprintf "expected one event, got %d" (List.length events))
      in
      let context = event |> member "context" in
      check bool "invalid pr number omitted" true
        (match context with
         | `Null -> true
         | _ -> context |> member "pr_id" |> fun value -> value = `Null))

let test_emit_sanitizes_invalid_utf8_before_persisting () =
  with_config (fun config ->
      let replacement = "\xEF\xBF\xBD" in
      ignore
        (Activity_graph.emit config ~kind:"message.broadcast"
           ~actor:(Activity_graph.entity ~kind:"agent" "bad\xffactor")
           ~tags:[ "message"; "bad\xfftag" ]
           ~payload:(`Assoc [ ("content", `String "bad\xffpayload") ])
           ());
      let event =
        match newest config ~limit:10 with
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
        (event.payload |> member "content" |> to_string))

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
           (newest config ~limit:100)))
;;

(* The counter only repeats what the rows say. An event numbered below them is
   one no reader looks for. *)
let test_a_lost_counter_continues_above_the_stored_rows () =
  with_config (fun config ->
      let counter =
        Filename.concat
          (store_dir config)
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

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  run "Activity Graph"
    [
      ( "store",
        [
          test_case "emitted events are read back in order" `Quick
            test_emitted_events_are_read_back_in_order;
          test_case "the limit counts accepted events" `Quick
            test_the_limit_counts_accepted_events;
          test_case "a read opens only the days it needs" `Quick
            test_a_read_opens_only_the_days_it_needs;
          test_case "rows that are not events are counted" `Quick
            test_rows_that_are_not_events_are_counted;
          test_case "emit sanitizes invalid utf8 before persisting" `Quick
            test_emit_sanitizes_invalid_utf8_before_persisting;
          test_case "concurrent emits number each event once" `Quick
            test_concurrent_emits_number_each_event_once;
          test_case "a lost counter continues above the stored rows" `Quick
            test_a_lost_counter_continues_above_the_stored_rows;
        ] );
      ( "context",
        [
          test_case "events json derives IDE context" `Quick
            test_events_json_derives_ide_context;
          test_case "events json normalizes IDE context file paths" `Quick
            test_events_json_normalizes_ide_context_file_paths;
          test_case "events json omits unsafe IDE context file paths" `Quick
            test_events_json_omits_unsafe_ide_context_file_paths;
          test_case "events json ignores invalid derived PR number" `Quick
            test_events_json_ignores_invalid_derived_pr_number;
        ] );
    ]
