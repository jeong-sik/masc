(* Where a Keeper's latest request starts, against the Memory writer's read
   end (RFC librarian-call-only-proposes §11.3, §12.2 W2). Both are counts of
   the checkpoint history's messages. They compare only on one trace, with no
   [Reset] line of the turn log between the two, and the lines between are
   the ones written after the older of the two. *)

open Alcotest
open Masc
module T = Agent_core.Types
module Start = Keeper_request_start
module Point = Keeper_covered_point
module Log = Keeper_turn_log
module Store = Keeper_turn_log_store

let trace_id = "request-start-trace"
let keeper_name = "request-start-keeper"
let text role body = T.make_message ~role [ T.Text body ]

let sends_from messages ~first_atom =
  Runtime_model_input_tail_window.sends_from
    (Runtime_model_input_tail_window.openings messages) ~first_atom
;;

let exchanges =
  [ text T.User "ask 0"; text T.Assistant "answer 0"; text T.User "ask 1"; text T.Assistant "answer 1" ]
;;

let test_it_counts_the_messages_of_the_atoms_left_out () =
  check int "a request that carries every atom sends from the first message" 0
    (sends_from exchanges ~first_atom:0);
  check int "one that opens at atom 2 leaves out two messages" 2
    (sends_from exchanges ~first_atom:2);
  check int "one past every atom leaves out the whole history" 4
    (sends_from exchanges ~first_atom:4)
;;

let test_a_tool_result_goes_with_its_atom () =
  let call = "call-0" in
  let history =
    [ text T.User "ask 0"
    ; T.make_message ~role:T.Assistant
        [ T.ToolUse { id = call; name = "fixture_tool"; input = `Assoc [] } ]
    ; T.make_message ~role:T.Tool ~tool_call_id:call
        [ T.ToolResult
            { tool_use_id = call
            ; content = "done"
            ; outcome = T.Tool_succeeded
            ; json = None
            ; content_blocks = None
            } ]
    ; text T.User "ask 1"
    ]
  in
  check int "leaving out atom 1 leaves out the result that joined it" 3
    (sends_from history ~first_atom:2)
;;

let test_a_pinned_message_does_not_move_it () =
  let history =
    [ text T.User "ask 0"; text T.Assistant "answer 0"; text T.System "context"; text T.User "ask 1" ]
  in
  check int "the pinned message rides the request, so nothing after atom 1 stays home" 2
    (sends_from history ~first_atom:2);
  check int "past every atom" 4 (sends_from history ~first_atom:3)
;;

let mark ?(trace = trace_id) closed_messages : Log.mark =
  { trace
  ; closed_messages
  ; session = "request-start-session"
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let log_id = Log.Log_id.fresh ()

let view ?(offset = 0) ?trace ?(within = Librarian_log.Whole) ~line closed_messages : Librarian_writer.view =
  { turn_log = log_id; turn_log_offset = offset; covers_through = Librarian_log.Through { line; within }
  ; covered = mark ?trace closed_messages
  ; working_state = None
  }
;;

let start ?(log_end = Start.Ended_at { turn_log = log_id; offset = 100 }) message : Start.t =
  { trace_id; sends_from = Start.From_message message; log_end }

let standing_label = function
  | Start.Unknown_until_next_request -> "unknown until the next request"
  | Start.View_unavailable -> "no view"
  | Start.No_read_end -> "no read end"
  | Start.Not_behind { sends_from; read_end } ->
    Printf.sprintf "not behind: sends from %d, read to %d" sends_from read_end
  | Start.Behind { sends_from; read_end } ->
    Printf.sprintf "behind: sends from %d, read to %d" sends_from read_end
  | Start.Not_comparable Start.Other_trace -> "not comparable: another trace"
  | Start.Not_comparable Start.Handoff_list -> "not comparable: a handoff list"
  | Start.Not_comparable (Start.Reset_between { offset }) ->
    Printf.sprintf "not comparable: a reset at byte %d" offset
  | Start.Not_comparable Start.Log_end_unread -> "not comparable: the log end was not read"
  | Start.Not_comparable Start.Lines_unread -> "not comparable: the lines were not read"
;;

let lines_label ({ line; within; log_end; _ } : Start.lines) =
  let partial = match within with Librarian_log.Whole -> false | Item _ | Bound_item _ -> true in
  Printf.sprintf "line %d, partial %b, request %d" line partial log_end
;;

let no_reset (_ : Start.lines) = Point.No_reset

(* The trace, the read end and the log end decide these before any line. *)
let not_asked (lines : Start.lines) : Point.unread_lines =
  fail ("the turn log was read " ^ lines_label lines)
;;

let compared ?(lines_since = no_reset) start view =
  standing_label (Start.of_view ~lines_since start view)
;;

let test_a_handoff_list_start_is_no_place_in_the_history () =
  let handoff log_end : Start.t = { trace_id; sends_from = Start.From_handoff_list; log_end } in
  List.iter
    (fun (what, log_end) ->
       check string what "not comparable: a handoff list"
         (compared ~lines_since:not_asked (handoff log_end) (view ~line:10 6)))
    [ "its messages have no number to compare", Start.Ended_at { turn_log = log_id; offset = 100 }
    ; "nor has one before the log was read", Start.Unread
    ]
;;

let test_a_start_at_the_read_end_is_not_behind () =
  check string "the request sends from where the writer read to" "not behind: sends from 6, read to 6"
    (compared (start 6) (view ~line:10 6));
  check string "or from before it" "not behind: sends from 4, read to 6"
    (compared (start 4) (view ~line:10 6))
;;

let test_a_start_past_the_read_end_is_behind () =
  check string "the messages from 6 to 8 are in neither" "behind: sends from 8, read to 6"
    (compared (start 8) (view ~line:10 6))
;;

let test_a_writer_that_read_nothing_has_no_read_end () =
  let nothing_read : Librarian_writer.view =
    { turn_log = log_id; turn_log_offset = 0; covers_through = Librarian_log.Before_first; covered = mark 0; working_state = None }
  in
  check string "no request starts past a read end that is not there" "no read end"
    (compared ~lines_since:not_asked (start 8) nothing_read)
;;

let test_another_trace_is_not_comparable () =
  check string "the counts are of two histories" "not comparable: another trace"
    (compared ~lines_since:not_asked (start 8) (view ~trace:"other-trace" ~line:10 6))
;;

let test_an_unread_log_end_is_not_comparable () =
  check string "which lines lie between is not known" "not comparable: the log end was not read"
    (compared ~lines_since:not_asked (start ~log_end:Start.Unread 8) (view ~line:10 6))
;;

let test_the_lines_between_follow_which_came_first () =
  let asked = ref [] in
  let lines_since lines =
    asked := lines_label lines :: !asked;
    Point.No_reset
  in
  let ask line within =
    let (_ : string) = compared ~lines_since (start 6) (view ~within ~line 6) in
    ()
  in
  ask 40 Librarian_log.Whole;
  ask 40 (Librarian_log.Item { store = Librarian_unit.Agent_core; at = 0 });
  ask 100 Librarian_log.Whole;
  ask 140 Librarian_log.Whole;
  check (list string) "the scan receives both endpoints"
    [ "line 40, partial false, request 100"
    ; "line 40, partial true, request 100"
    ; "line 100, partial false, request 100"
    ; "line 140, partial false, request 100"
    ]
    (List.rev !asked)
;;

let test_a_reset_between_is_not_comparable () =
  check string "the count started again between them" "not comparable: a reset at byte 70"
    (compared
       ~lines_since:(fun (_ : Start.lines) -> Point.Reset_at { offset = 70 })
       (start 8) (view ~line:10 6));
  check string "lines that cannot be read decide nothing" "not comparable: the lines were not read"
    (compared
       ~lines_since:(fun (_ : Start.lines) -> Point.Not_scanned { detail = "fixture" })
       (start 8) (view ~line:10 6))
;;

let log_mark closed_messages = mark closed_messages
let started = Log.Log_started { id = log_id; at = 100.0; mark = log_mark 0 }

let opened baseline =
  Log.Opened
    { at = 101.0
    ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:1
    ; runtime = "fixture"
    ; task = Log.No_task
    ; stimuli = []
    ; baseline = log_mark baseline
    }
;;

let closed ~turn after =
  Log.Closed
    { turn; at = 102.0; outcome = Log.Completed; after = log_mark after; unattributed = []; own = [] }
;;

let reset ~before ~after =
  Log.Reset
    { at = 103.0
    ; cause = Log.Announced Log.Cleared
    ; before = log_mark before
    ; after = log_mark after
    ; closed_before = []
    }
;;

(* A turn log of [lines] after its first line, the byte each starts at, and
   where the log ends. *)
let turn_log lines =
  let path =
    Store.path_for_keepers_dir ~keepers_dir:(Filename.temp_dir "request-start" "") ~keeper_id:keeper_name
  in
  let append at_end line =
    match Store.append ~path ~at_end (line, []) with
    | Ok (appended : Store.appended) -> appended
    | Error (_ : Store.append_error) -> fail "the fixture turn log was not written"
  in
  let first = append 0 started in
  let log_end, offsets =
    List.fold_left
      (fun (at_end, offsets) line ->
         let appended = append at_end line in
         appended.Store.new_end, appended.Store.last_at :: offsets)
      (first.Store.new_end, [])
      lines
  in
  path, List.rev offsets, log_end
;;

let unread_label = function
  | Point.No_reset -> "no reset"
  | Point.Reset_at { offset } -> Printf.sprintf "reset at %d" offset
  | Point.Not_scanned { detail = (_ : string) } -> "not scanned"
;;

let test_resets_are_found_from_the_given_line () =
  let turns_path, offsets, log_end =
    turn_log [ opened 0; closed ~turn:0 2; reset ~before:2 ~after:0; opened 0; closed ~turn:0 4 ]
  in
  let from offset =
    unread_label (Point.read_unread_lines ~turns_path ~turn_log:log_id
                    ~request:(Some offset) ~line:(List.nth offsets 4)
                    ~offset:log_end ~covered:(log_mark 4) ~within:Whole)
  in
  check string "a reset after the line" (Printf.sprintf "reset at %d" (List.nth offsets 2))
    (from (List.nth offsets 0));
  check string "the reset's own line" (Printf.sprintf "reset at %d" (List.nth offsets 2))
    (from (List.nth offsets 2));
  check string "past it" "no reset" (from (List.nth offsets 3));
  check string "at the end of the log" "no reset" (from log_end);
  check string "a byte inside a line starts none" "not scanned" (from (List.nth offsets 1 + 1));
  check string "request beyond the file" "not scanned" (from (log_end + 1));
  check string "request inside a later row" "not scanned" (from (log_end - 1))
;;

let with_workspace body =
  let base = Filename.temp_dir "request-start-workspace" "" in
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base)
  @@ fun () -> body (Workspace.default_config base)
;;

let test_the_log_end_is_where_the_turn_log_ends () =
  with_workspace
  @@ fun config ->
  (match Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 3) with
   | { log_end = Start.Before_start; sends_from = Start.From_message 3; trace_id = start_trace } ->
     check string "the start names its trace" trace_id start_trace
   | { log_end = Start.Ended_at _ | Start.Before_start | Start.Unread; _ } ->
     fail "a Keeper without a turn log cannot supply an identity");
  Masc_test_deps.start_turn_log
    ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_name ~trace_id ~closed_messages:0;
  let rows_end =
    match
      Store.read_tail
        (Store.path_for_keepers_dir
           ~keepers_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_id:keeper_name)
    with
    | Ok (Store.Written { rows_end; _ }) -> rows_end
    | Ok Store.Nothing_written | Error (_ : Store.read_error) -> fail "the fixture log has no line"
  in
  match Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 3) with
  | { log_end = Start.Ended_at { offset; _ }; _ } -> check int "past its last line" rows_end offset
  | { log_end = Start.Before_start | Start.Unread; _ } -> fail "a readable turn log was not read"
;;

let test_started_request_and_writer_use_the_same_turn_log () =
  with_workspace
  @@ fun config ->
  let path = Store.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper_name in
  let initial = Result.get_ok (Store.append ~path ~at_end:0 (started, [])) in
  let request = Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 4) in
  Start.record ~config ~keeper_name request;
  let standing line = Start.standing ~config ~keeper_name
      (Some (view ~line ~offset:(Unix.stat path).st_size 2)) in
  let rejected line =
    match standing line with Start.Not_comparable Lines_unread -> ()
    | outcome -> fail (standing_label outcome)
  in
  rejected initial.new_end;
  let appended = Result.get_ok (Store.append ~path ~at_end:initial.new_end
      (opened 0, [closed ~turn:0 2])) in
  rejected initial.new_end;
  rejected (appended.last_at + 1);
  (match standing appended.last_at with
   | Start.Behind { sends_from = 4; read_end = 2 } -> ()
   | outcome -> fail (standing_label outcome));
  Unix.truncate path appended.last_at;
  let _ = Result.get_ok (Store.append ~path ~at_end:appended.last_at
      (reset ~before:2 ~after:0, [])) in
  let later = Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 4) in
  Start.record ~config ~keeper_name later;
  (match Start.standing ~config ~keeper_name
           (Some (view ~line:appended.last_at ~offset:appended.new_end 2)) with
   | Start.Not_comparable Lines_unread -> ()
   | outcome -> fail (standing_label outcome));
  Start.record ~config ~keeper_name request;
  let replacement = Log.Log_started { id = Log.Log_id.fresh (); at = 100.; mark = log_mark 0 } in
  Sys.remove path;
  let replaced = Result.get_ok (Store.append ~path ~at_end:0
      (replacement, [opened 0; closed ~turn:0 2])) in
  check int "same length" appended.new_end replaced.new_end;
  rejected appended.last_at;
  let now = Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 4) in
  (match Start.of_view ~lines_since:not_asked now (view ~line:appended.last_at 2) with
   | Start.Not_comparable Lines_unread -> ()
   | outcome -> fail (standing_label outcome));
  let append row = Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ]
      0o600 path (fun oc -> output_string oc row) in
  append "bad";
  (match (Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 4)).log_end with
   | Ended_at { offset; _ } -> check int "fragment excluded" replaced.new_end offset
   | _ -> fail "the preceding tail is still valid");
  append "\n";
  (match (Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 4)).log_end with
   | Unread -> () | _ -> fail "an undecodable final row cannot establish a request boundary");
  Start.forget ~config ~keeper_name
;;

let test_standing_rechecks_the_same_log () =
  with_workspace
  @@ fun config ->
  let path =
    Store.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_id:keeper_name
  in
  let append at_end lines = Result.get_ok (Store.append ~path ~at_end lines) in
  let first = append 0 (started, []) in
  let unit = append first.new_end (opened 0, [ closed ~turn:first.new_end 2 ]) in
  let read_end = view ~line:unit.last_at ~offset:unit.new_end 2 in
  let next = append unit.new_end (opened 2, [ closed ~turn:unit.new_end 4 ]) in
  let record sends_from offset =
    Start.record ~config ~keeper_name (start ~log_end:(Ended_at { turn_log = log_id; offset }) sends_from)
  in
  let expect wanted view =
    let actual = Start.standing ~config ~keeper_name (Some view) in
    if actual <> wanted then failf "expected %s, got %s" (standing_label wanted) (standing_label actual)
  in
  Fun.protect ~finally:(fun () -> Start.forget ~config ~keeper_name)
  @@ fun () ->
  let behind = Start.Behind { sends_from = 4; read_end = 2 } in
  let new_request () =
    let request = Start.of_request ~config ~keeper_name ~trace_id ~sends_from:(Start.From_message 4) in
    let lines_since (lines : Start.lines) =
      check bool "the decode index follows the writer across requests" true
        (lines.turn_log == read_end.turn_log);
      Point.No_reset
    in
    check string "the request and writer still agree on the log" (standing_label behind)
      (compared ~lines_since request read_end);
    Start.record ~config ~keeper_name request
  in
  new_request ();
  expect behind read_end;
  expect behind read_end;
  new_request ();
  expect behind read_end;
  (* A previously ordinary close is now the writer's named line. Check
     its full mark. The request must still fall at a row boundary. *)
  expect (Not_comparable Lines_unread) (view ~line:next.last_at ~offset:next.new_end 3);
  expect (Not_behind { sends_from = 4; read_end = 4 })
    (view ~line:next.last_at ~offset:next.new_end 4);
  record 4 (unit.new_end + 1);
  expect (Not_comparable Lines_unread) read_end;
  record 2 next.new_end;
  expect (Not_behind { sends_from = 2; read_end = 2 }) read_end;
  let change byte =
    Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun oc ->
      Out_channel.seek oc (Int64.of_int unit.new_end);
      output_char oc byte)
  in
  change '!';
  check int "same log length" next.new_end (Unix.stat path).st_size;
  expect (Not_comparable Lines_unread) read_end;
  change '{';
  expect (Not_behind { sends_from = 2; read_end = 2 }) read_end;
  let (_ : Store.appended) = append next.new_end (reset ~before:4 ~after:0, []) in
  expect (Not_comparable (Reset_between { offset = next.new_end })) read_end;
  Unix.truncate path unit.new_end;
  expect (Not_comparable Lines_unread) read_end;
  Sys.remove path;
  expect (Not_comparable Lines_unread) read_end
;;

let test_the_latest_start_is_kept_until_the_next () =
  with_workspace
  @@ fun config ->
  check string "before any request" "unknown until the next request"
    (standing_label (Start.standing ~config ~keeper_name None));
  Start.record ~config ~keeper_name (start 4);
  Start.record ~config ~keeper_name (start 6);
  (match Start.latest ~config ~keeper_name with
   | Some { sends_from = Start.From_message message; _ } ->
     check int "the next request overwrites the start" 6 message
   | Some { sends_from = Start.From_handoff_list; _ } -> fail "the start is a place in the history"
   | None -> fail "the recorded start is gone");
  check string "a start without the writer's view has no view" "no view"
    (standing_label (Start.standing ~config ~keeper_name None));
  Start.forget ~config ~keeper_name;
  check string "a forgotten Keeper has no start" "unknown until the next request"
    (standing_label (Start.standing ~config ~keeper_name None))
;;

let () =
  run "keeper_request_start"
    [ ( "where a request starts"
      , [ test_case "it counts the messages of the atoms left out" `Quick
            test_it_counts_the_messages_of_the_atoms_left_out
        ; test_case "a tool result goes with its atom" `Quick test_a_tool_result_goes_with_its_atom
        ; test_case "a pinned message does not move it" `Quick test_a_pinned_message_does_not_move_it
        ] )
    ; ( "against the read end"
      , [ test_case "a start at the read end is not behind" `Quick
            test_a_start_at_the_read_end_is_not_behind
        ; test_case "a start past the read end is behind" `Quick
            test_a_start_past_the_read_end_is_behind
        ; test_case "a handoff list start is no place in the history" `Quick
            test_a_handoff_list_start_is_no_place_in_the_history
        ; test_case "a writer that read nothing has no read end" `Quick
            test_a_writer_that_read_nothing_has_no_read_end
        ; test_case "another trace is not comparable" `Quick test_another_trace_is_not_comparable
        ; test_case "an unread log end is not comparable" `Quick
            test_an_unread_log_end_is_not_comparable
        ; test_case "the lines between follow which came first" `Quick
            test_the_lines_between_follow_which_came_first
        ; test_case "a reset between is not comparable" `Quick test_a_reset_between_is_not_comparable
        ] )
    ; ( "turn log"
      , [ test_case "resets are found from the given line" `Quick
            test_resets_are_found_from_the_given_line
        ; test_case "W2 requires the named file and writer unit" `Quick
            test_started_request_and_writer_use_the_same_turn_log
        ; test_case "standing rechecks changed rows, request and writer boundaries" `Quick
            test_standing_rechecks_the_same_log
        ; test_case "the log end is where the turn log ends" `Quick
            test_the_log_end_is_where_the_turn_log_ends
        ] )
    ; ( "kept in memory"
      , [ test_case "the latest start is kept until the next" `Quick
            test_the_latest_start_is_kept_until_the_next
        ] )
    ]
;;
