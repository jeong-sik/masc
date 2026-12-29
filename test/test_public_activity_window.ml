(** The kept window of public activity events. *)

open Masc

let test_activity_events_revalidate_public_parents () =
  Masc_test_deps.ensure_rng_initialized ();
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "board-activity-access" "" in
  let config = Workspace.default_config base_path in
  Fun.protect ~finally:(fun () ->
    Board_dispatch.reset_for_test ();
    Board.reset_global_for_test ();
    Fs_compat.remove_tree base_path) @@ fun () ->
  ignore (Workspace.init config ~agent_name:None : string);
  Board_dispatch.reset_for_test ();
  Board.reset_global_for_test ();
  let lookup = Recipient_lookup.make (fun candidate ->
    Ok (Result.to_option (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate)))) in
  Result.get_ok (Board_dispatch.init_jsonl ~base_path ~recipient_lookup:lookup ());
  let create visibility content =
    match Board_dispatch.create_post ~author:"writer" ~content ~visibility
      ~post_kind:Board.Human_post () with
    | Ok post -> post
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
  in
  let public = create Board.Public "public body" in
  let private_ = create Board.Direct "@reader private body" in
  let public_id = Board.Post_id.to_string public.id in
  let private_id = Board.Post_id.to_string private_.id in
  let emit post_id content = ignore (Activity_graph.emit config ~kind:"board.posted"
    ~subject:(Activity_graph.entity ~kind:"post" post_id)
    ~payload:(`Assoc [ "post_id", `String post_id; "content", `String content ]) ()) in
  emit public_id "public body";
  emit private_id "private body from old runtime";
  emit "p-deleted" "orphaned old body";
  let private_comment = Result.get_ok (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:private_id
    ~author:"writer" ~content:"private comment" ()) in
  ignore (Activity_graph.emit config ~kind:"board.voted"
    ~subject:(Activity_graph.entity ~kind:"comment" (Board.Comment_id.to_string private_comment.id))
    ~payload:(`Assoc [ "target_kind", `String "comment"
      ; "target_id", `String (Board.Comment_id.to_string private_comment.id) ]) ());
  let board_tool = Tool_name.Board_name.to_string Tool_name.Board_name.Board_post in
  List.iter (fun fields ->
    ignore (Activity_graph.emit config ~kind:"tool.called"
      ~payload:(`Assoc (("tool_name", `String board_tool) :: fields)) ()))
    [ [ "tool_args_preview", `String "private body in old tool preview" ]
    ; [ "tool_io_redacted", `Bool true
      ; "content", `String "private body despite a forged redaction flag" ] ];
  ignore (Activity_graph.emit config ~kind:"tool.called"
    ~payload:(`Assoc [ "tool_name", `String board_tool
      ; "success", `Bool true; "tool_io_redacted", `Bool true ]) ());
  let cache = Public_activity_window.For_testing.make_cache () in
  let window_at at =
    match Public_activity_window.For_testing.refresh ~config ~now:(fun () -> at) ~cache with
    | Ok window -> window
    | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  in
  let count (window : Activity_graph.newest) = List.length window.events in
  let first = window_at 100. in
  let text =
    String.concat "\n"
      (List.map
         (fun event -> Yojson.Safe.to_string (Activity_graph.event_to_yojson event))
         first.events)
  in
  Alcotest.(check bool) "old private/orphan rows are filtered" false
    (String_util.contains_substring text "private body"
     || String_util.contains_substring text "orphaned old body");
  Alcotest.(check int) "public row and redacted tool metadata remain" 2 (count first);
  ignore (Activity_graph.emit config ~kind:"agent.joined" ~payload:(`Assoc []) ());
  Alcotest.(check bool) "the window is kept for ten seconds" true (first == window_at 109.);
  Alcotest.(check int) "and read again after them" 3 (count (window_at 110.));
  ignore (Result.get_ok (Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id:public_id));
  Alcotest.(check int) "a deleted parent takes its event out of a window still in its time" 2
    (count (window_at 111.));
  let store = Dated_jsonl.Store.(dir (at (Workspace_utils.dated_store_root config) Root.Activity_events)) in
  Fs_compat.remove_tree store;
  Fs_compat.save_file store "not a folder";
  match Public_activity_window.For_testing.refresh ~config ~now:(fun () -> 200.) ~cache with
  | Error (Dated_jsonl.Not_a_directory { path }) -> Alcotest.(check string) "the store" store path
  | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  | Ok window -> Alcotest.failf "%d events from a store that does not read" (count window)
;;

(* The log holds rows written with a call's arguments or its error in them, and
   a Keeper's own calls can end with an outcome that quotes the call or name a
   Task by words instead of its id. *)
let test_activity_events_leave_out_the_words_of_a_call () =
  Masc_test_deps.ensure_rng_initialized ();
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "tool-activity-words" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None : string);
  let words = "meant for one person" in
  let logged kind field =
    ignore (Activity_graph.emit config ~kind
      ~payload:(`Assoc [ "tool_name", `String "logged"; field ]) () : Activity_graph.event)
  in
  List.iter (logged "tool.called")
    [ "message", `String words; "error", `String words; "tool_args_preview", `String words ];
  List.iter (logged "keeper.tool_exec")
    [ "typed_outcome", Keeper_tool_outcome.to_json (Keeper_tool_outcome.Error { reason = words })
    ; "task_id", `String words ];
  let meta =
    Result.get_ok
      (Masc_test_deps.meta_of_json_fixture
         (`Assoc [ "name", `String "worker"; "trace_id", `String "trace-worker" ]))
  in
  List.iter (fun (tool_name, task_id, outcome) ->
    Keeper_tool_activity.emit_tool_exec ~config ~meta ~tool_name ~disposition:Tool_measurement.Failed ~duration_ms:1
      ~typed_outcome:(Some outcome) ~provider:"in_process" ~keeper_turn_id:(Some 7)
      ~agent_core_turn:2 ~task_id:(Some task_id) ())
    [ "failed", "task-007", Keeper_tool_outcome.Error { reason = words }
    ; "blocked", "task-007", Keeper_tool_outcome.No_progress
        { reason = Keeper_tool_outcome.Resource_conflict { resource = words } }
    ; "idle", words, Keeper_tool_outcome.No_progress { reason = Keeper_tool_outcome.No_work_available }
    ; "worked", "task-007", Keeper_tool_outcome.Progress ];
  let events =
    match Public_activity_window.read config with
    | Ok window -> window.events
    | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  in
  List.iter
    (fun event ->
       let row = Yojson.Safe.to_string (Activity_graph.event_to_yojson event) in
       if String_util.contains_substring row words
       then Alcotest.failf "a row holds the words of a call: %s" row)
    events;
  Alcotest.(check (list string)) "the Keeper's calls are still shown"
    [ "failed"; "blocked"; "idle"; "worked" ]
    (List.map
       (fun (event : Activity_graph.event) ->
          Yojson.Safe.Util.(event.payload |> member "tool_name" |> to_string))
       events)
;;

let () = Alcotest.run "Public_activity_window" [
  "window", [
    Alcotest.test_case "Public parents are revalidated" `Quick test_activity_events_revalidate_public_parents;
    Alcotest.test_case "the words of a call are left out" `Quick test_activity_events_leave_out_the_words_of_a_call]]
