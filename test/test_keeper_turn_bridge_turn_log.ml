(* The turns carried across a runtime switch, read from the Keeper's turn log
   and the ledger of turns an official client answered (RFC
   librarian-call-only-proposes §11.8). One scene per rule. *)

open Alcotest
open Masc
module Turn_log = Keeper_turn_log
module Bridge = Keeper_turn_bridge

let keeper_name = "bridge-keeper"
let trace_id = "bridge-trace"
let turn n = Ids.Turn_ref.make ~trace_id ~absolute_turn:n
let mark = Masc_test_deps.turn_log_mark ~trace_id ~closed_messages:0

let session_a =
  { Bridge.client_kind = Keeper_semantic_execution.Codex
  ; runtime_id = "codex.a"
  ; session_id = "thread-a"
  }
;;

let session_b =
  { Bridge.client_kind = Keeper_semantic_execution.Claude_code
  ; runtime_id = "claude.b"
  ; session_id = "session-b"
  }
;;

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let with_workspace f () =
  let base_path = Filename.temp_file "turn-bridge-turn-log" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base_path)
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs (fun () -> f base_path)
;;

let log_path base_path =
  Keeper_turn_log_store.path_for_keepers_dir
    ~keepers_dir:(Common.keepers_runtime_dir_of_base ~base_path)
    ~keeper_id:keeper_name
;;

(* [line] at the end of the turn log. Answers the offset it starts at. *)
let append base_path line =
  let path = log_path base_path in
  let at_end =
    match Keeper_turn_log_store.read_tail path with
    | Ok Keeper_turn_log_store.Nothing_written -> 0
    | Ok (Keeper_turn_log_store.Written { rows_end; _ }) -> rows_end
    | Error error -> fail (Keeper_turn_log_store.read_error_to_string error)
  in
  match Keeper_turn_log_store.append ~path ~at_end (line, []) with
  | Ok { Keeper_turn_log_store.last_at; new_end = (_ : int) } -> last_at
  | Error (_ : Keeper_turn_log_store.append_error) -> fail "the turn log line was not appended"
;;

let start base_path =
  let (_ : int) =
    append base_path (Turn_log.Log_started { id = Turn_log.Log_id.fresh (); at = 1.0; mark })
  in
  ()
;;

(* What an Agent Core closing save closed: the turn's [own]. *)
let saved_head =
  [ { Turn_log.bundle = Agent_core.Checkpoint_objects.digest_of_bytes "head"; skip = 0; take = 2 }
  ]
;;

let close_turn ?(own = []) ?(after = mark) base_path n outcome =
  let opened =
    append
      base_path
      (Turn_log.Opened
         { at = 2.0
         ; turn_ref = turn n
         ; runtime = "fixture"
         ; task = Turn_log.No_task
         ; stimuli = []
         ; baseline = mark
         })
  in
  let (_ : int) =
    append
      base_path
      (Turn_log.Closed { turn = opened; at = 3.0; outcome; after; unattributed = []; own })
  in
  ()
;;

let reset ?(after = mark) base_path cause =
  let (_ : int) =
    append
      base_path
      (Turn_log.Reset { at = 4.0; cause; before = mark; after; closed_before = [] })
  in
  ()
;;

let mark_at ?(trace = trace_id) closed_messages =
  Masc_test_deps.turn_log_mark ~trace_id:trace ~closed_messages
;;

(* A turn the writer closes on a head that moved to [trace]: the reset of
   the replaced head goes in front of the [Closed] line. *)
let close_turn_on_replaced_head base_path n ~trace outcome =
  let opened =
    append
      base_path
      (Turn_log.Opened
         { at = 2.0
         ; turn_ref = turn n
         ; runtime = "fixture"
         ; task = Turn_log.No_task
         ; stimuli = []
         ; baseline = mark
         })
  in
  reset ~after:(mark_at ~trace 0) base_path Turn_log.Unannounced;
  let (_ : int) =
    append
      base_path
      (Turn_log.Closed
         { turn = opened; at = 3.0; outcome; after = mark_at ~trace 9; unattributed = []; own = [] })
  in
  ()
;;

(* The history lines a turn left: its request and, when it answered, its
   reply. *)
let history base_path =
  Keeper_context_runtime.create_session
    ~session_id:trace_id
    ~base_dir:(Keeper_fs.session_store_path_for_base_path base_path)
;;

let ask history n =
  Keeper_context_runtime.persist_message
    ~keeper_name
    ~turn_ref:(turn n)
    ~source:Keeper_types_support.Direct_user
    history
    (Agent_core.Types.user_msg (Printf.sprintf "ask %d" n))
;;

let reply history n =
  Keeper_context_runtime.persist_message
    ~keeper_name
    ~turn_ref:(turn n)
    ~source:Keeper_types_support.Direct_assistant
    history
    (Agent_core.Types.assistant_msg (Printf.sprintf "reply %d" n))
;;

let answered ?session base_path n =
  match Bridge.record_client_turn ~base_path ~keeper_name { Bridge.turn_ref = turn n; session } with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let bridged base_path ~existing_messages =
  Bridge.uncheckpointed_official_turns
    ~base_path
    ~keeper_name
    ~trace_id
    ~session_dir:(Filename.concat (Keeper_fs.session_store_path_for_base_path base_path) trace_id)
    ~existing_messages
;;

let bridged_texts base_path ~existing_messages =
  match bridged base_path ~existing_messages with
  | Ok messages -> List.map Agent_core.Types.text_of_message messages
  | Error error -> fail (Bridge.bridge_load_error_to_string error)
;;

let bridged_after ?(head_closed_messages = 6) base_path ~first_message ~tail_messages =
  match
    Bridge.uncheckpointed_official_turns_after
      ~base_path
      ~keeper_name
      ~trace_id
      ~session_dir:(Filename.concat (Keeper_fs.session_store_path_for_base_path base_path) trace_id)
      ~first_message
      ~head_closed_messages
      ~tail_messages
  with
  | Ok tail_bridge -> tail_bridge
  | Error error -> fail (Bridge.bridge_load_error_to_string error)
;;

let handoff base_path (key : Bridge.session_key) =
  Bridge.intervening_context_for_official_resume
    ~base_path
    ~keeper_name
    ~trace_id
    ~client_kind:key.client_kind
    ~runtime_id:key.runtime_id
    ~session_id:key.session_id
;;

let handoff_text base_path key =
  match handoff base_path key with
  | Ok text -> text
  | Error error -> fail (Bridge.bridge_load_error_to_string error)
;;

let contains text part = String_util.contains_substring text part

(* (a) Agent Core takes over after official client turns: it is handed the
   turns an official client answered since the last save of the head, failed
   ones too, and not an Agent Core turn that failed before its save. *)
let test_agent_core_takes_over =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  ask history 2;
  reply history 2;
  close_turn ~own:saved_head base_path 2 Turn_log.Completed;
  ask history 3;
  reply history 3;
  answered base_path 3;
  close_turn base_path 3 Turn_log.Completed;
  ask history 4;
  answered base_path 4;
  close_turn base_path 4 Turn_log.Errored;
  ask history 5;
  close_turn base_path 5 Turn_log.Errored;
  let first = bridged_texts base_path ~existing_messages:[] in
  check
    (list string)
    "the official turns after the save, in the order they closed"
    [ "ask 3"; "reply 3"; "ask 4" ]
    first;
  let carried =
    match bridged base_path ~existing_messages:[] with
    | Ok messages -> messages
    | Error error -> fail (Bridge.bridge_load_error_to_string error)
  in
  check
    (list string)
    "a history that already holds them is handed nothing again"
    []
    (bridged_texts base_path ~existing_messages:carried)
;;

(* (b) Session A resumes after session B ran: A is told B's turns and not
   its own, nor an Agent Core turn that failed before its save. Once A settles
   again, nothing is left to tell. *)
let test_resume_after_another_session =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered ~session:session_a base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  ask history 2;
  reply history 2;
  answered ~session:session_b base_path 2;
  close_turn base_path 2 Turn_log.Completed;
  ask history 3;
  close_turn base_path 3 Turn_log.Errored;
  ask history 4;
  reply history 4;
  answered ~session:session_b base_path 4;
  close_turn base_path 4 Turn_log.Completed;
  (match handoff_text base_path session_a with
   | None -> fail "session A must be told what ran after its turn"
   | Some text ->
     check bool "B's first turn" true (contains text "reply 2");
     check bool "B's second turn" true (contains text "reply 4");
     check bool "not A's own turn" false (contains text "ask 1");
     check bool "not the Agent Core turn that failed before its save" false
       (contains text "ask 3"));
  ask history 5;
  reply history 5;
  answered ~session:session_a base_path 5;
  close_turn base_path 5 Turn_log.Completed;
  check (option string) "after A settles again" None (handoff_text base_path session_a)
;;

(* (c) A clear drops the turns before it. A recovering purge keeps them. *)
let test_counted_reset =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  reset base_path (Turn_log.Announced Turn_log.Recovered);
  ask history 2;
  reply history 2;
  answered base_path 2;
  close_turn base_path 2 Turn_log.Completed;
  check
    (list string)
    "a recovering purge keeps the turns before it"
    [ "ask 1"; "reply 1"; "ask 2"; "reply 2" ]
    (bridged_texts base_path ~existing_messages:[]);
  reset base_path (Turn_log.Announced Turn_log.Cleared);
  ask history 3;
  reply history 3;
  answered base_path 3;
  close_turn base_path 3 Turn_log.Completed;
  check
    (list string)
    "a clear drops the turns before it"
    [ "ask 3"; "reply 3" ]
    (bridged_texts base_path ~existing_messages:[])
;;

(* (d) A turn log line that does not decode refuses the bridge. It is not
   passed over. *)
let test_undecodable_line =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_binary ]
    0o600
    (log_path base_path)
    (fun channel -> output_string channel "not a turn log line\n");
  match bridged base_path ~existing_messages:[] with
  | Error (Bridge.Turn_log_refused (Bridge.Line_undecodable { reason = Keeper_turn_log_store.Not_json; _ })) -> ()
  | Error error -> fail ("refused for another reason: " ^ Bridge.bridge_load_error_to_string error)
  | Ok (_ : Agent_core.Types.message list) ->
    fail "a line that does not decode must refuse the bridge"
;;

(* (e) A session with no ledger line is told nothing. A ledger line whose
   turn the turn log does not hold is refused: where the turns after it start
   is not known. *)
let test_session_without_a_ledger_line =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered ~session:session_b base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  check (option string) "no ledger line, nothing told" None (handoff_text base_path session_a);
  answered ~session:session_a base_path 9;
  match handoff base_path session_a with
  | Error (Bridge.Cursor_turn_not_in_log missing) ->
    check string "the missing turn" (Ids.Turn_ref.to_string (turn 9))
      (Ids.Turn_ref.to_string missing)
  | Error error -> fail ("refused for another reason: " ^ Bridge.bridge_load_error_to_string error)
  | Ok (_ : string option) -> fail "a session whose turn is not in the turn log must be refused"
;;

(* (f) A turn the log closes twice is handed over once, where it first
   closed, and a turn the history already holds is not handed over. The
   others keep the order they closed in; each turn's lines keep the order
   they were written in, though the turns' lines interleave. *)
let test_each_turn_once_in_closing_order =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  ask history 2;
  ask history 3;
  reply history 2;
  reply history 1;
  reply history 3;
  ask history 4;
  List.iter (answered base_path) [ 1; 2; 3; 4 ];
  close_turn base_path 2 Turn_log.Completed;
  close_turn base_path 1 Turn_log.Completed;
  close_turn base_path 3 Turn_log.Completed;
  close_turn base_path 2 Turn_log.Completed;
  close_turn base_path 4 Turn_log.Errored;
  let holds_turn_3 text =
    { (Agent_core.Types.assistant_msg text) with
      Agent_core.Types.metadata =
        [ Bridge.bridged_turn_ref_metadata_key, `String (Ids.Turn_ref.to_string (turn 3)) ]
    }
  in
  check
    (list string)
    "turns 2, 1 and 4 once each, in the order they first closed"
    [ "ask 2"; "reply 2"; "ask 1"; "reply 1"; "ask 4" ]
    (bridged_texts base_path ~existing_messages:[ holds_turn_3 "ask 3"; holds_turn_3 "reply 3" ])
;;

(* A tail is handed what the whole history would be handed, or told to read
   the whole history: a pending turn whose stamps it does not hold and whose
   close marked fewer closed messages than the tail skips may be stamped
   before it, and a head replaced since the log's last line is a reset the
   log has not written yet. *)
let test_a_tail_bridges_as_the_whole_history =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered base_path 1;
  close_turn ~after:(mark_at 4) base_path 1 Turn_log.Completed;
  ask history 2;
  reply history 2;
  answered base_path 2;
  close_turn ~after:(mark_at 6) base_path 2 Turn_log.Completed;
  let stamped n text =
    { (Agent_core.Types.assistant_msg text) with
      Agent_core.Types.metadata =
        [ Bridge.bridged_turn_ref_metadata_key, `String (Ids.Turn_ref.to_string (turn n)) ]
    }
  in
  let whole =
    List.init 4 (fun index -> Agent_core.Types.user_msg (Printf.sprintf "older %d" index))
    @ [ stamped 1 "ask 1"; stamped 1 "reply 1" ]
  in
  let whole_answer = bridged_texts base_path ~existing_messages:whole in
  check (list string) "the whole history is handed turn 2" [ "ask 2"; "reply 2" ] whole_answer;
  let rec drop count = function
    | (_ : Agent_core.Types.message) :: rest when count > 0 -> drop (count - 1) rest
    | messages -> messages
  in
  List.iter
    (fun first_message ->
       match bridged_after base_path ~first_message ~tail_messages:(drop first_message whole) with
       | Bridge.Bridged messages ->
         check (list string) (Printf.sprintf "a tail from %d is handed the same" first_message)
           whole_answer (List.map Agent_core.Types.text_of_message messages)
       | Bridge.Whole_history_required reason ->
         failf "a tail from %d: %s" first_message (Bridge.whole_history_required_to_string reason))
    [ 0; 4; 5 ];
  (match bridged_after base_path ~first_message:6 ~tail_messages:[] with
   | Bridge.Whole_history_required (Bridge.Closed_before_base { turn_ref; closed_messages }) ->
     check string "the turn whose stamps may be before the tail" (Ids.Turn_ref.to_string (turn 1))
       (Ids.Turn_ref.to_string turn_ref);
     check int "its close's mark" 4 closed_messages
   | Bridge.Whole_history_required
       ( Bridge.Closed_on_another_trace _ | Bridge.Recovered_since_close _
       | Bridge.Head_replaced_since_last_line _ ) ->
     fail "turn 1 closed on this trace with no purge since, on the head the log last saw"
   | Bridge.Bridged (_ : Agent_core.Types.message list) ->
     fail "a tail past turn 1's stamps bridged it");
  (match bridged_after ~head_closed_messages:5 base_path ~first_message:4 ~tail_messages:(drop 4 whole) with
   | Bridge.Whole_history_required (Bridge.Head_replaced_since_last_line { last_mark }) ->
     check int "the mark the last line left" 6 last_mark.closed_messages
   | Bridge.Whole_history_required
       (Bridge.Closed_before_base _ | Bridge.Closed_on_another_trace _ | Bridge.Recovered_since_close _) ->
     fail "the head fell below the last line's mark"
   | Bridge.Bridged (_ : Agent_core.Types.message list) ->
     fail "a head below the last line's mark bridged on the old marks");
  ask history 3;
  answered base_path 3;
  close_turn_on_replaced_head base_path 3 ~trace:"other-trace" Turn_log.Errored;
  match
    bridged_after ~head_closed_messages:9 base_path ~first_message:4 ~tail_messages:(drop 4 whole)
  with
  | Bridge.Whole_history_required (Bridge.Head_replaced_since_last_line { last_mark }) ->
    check string "the log last saw the head on another trace" "other-trace" last_mark.trace
  | Bridge.Whole_history_required
      (Bridge.Closed_before_base _ | Bridge.Closed_on_another_trace _ | Bridge.Recovered_since_close _) ->
    fail "the log's last line left the head on another trace"
  | Bridge.Bridged (_ : Agent_core.Types.message list) ->
    fail "a turn closed after the head moved to another trace was bridged"
;;

(* A recovering purge keeps the history without counting as a reset, and
   can drop messages before a pending turn's lines: a tail is told to read
   the whole history, which still bridges the turn. *)
let test_a_recovering_purge_sends_a_tail_to_the_whole_history =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  ask history 1;
  reply history 1;
  answered base_path 1;
  close_turn ~after:(mark_at 4) base_path 1
    Turn_log.Completed;
  reset base_path (Turn_log.Announced Turn_log.Recovered);
  check (list string) "the whole history is still handed turn 1" [ "ask 1"; "reply 1" ]
    (bridged_texts base_path ~existing_messages:[]);
  match bridged_after base_path ~first_message:2 ~tail_messages:[] with
  | Bridge.Whole_history_required (Bridge.Recovered_since_close { turn_ref }) ->
    check string "the turn closed before the purge" (Ids.Turn_ref.to_string (turn 1))
      (Ids.Turn_ref.to_string turn_ref)
  | Bridge.Whole_history_required
      ( Bridge.Closed_before_base _ | Bridge.Closed_on_another_trace _
      | Bridge.Head_replaced_since_last_line _ ) ->
    fail "the purge, not the mark, is why"
  | Bridge.Bridged (_ : Agent_core.Types.message list) ->
    fail "a tail after a recovering purge bridged on the old mark"
;;

(* A turn that closed after a recovering purge keeps its mark, and a tail
   that starts exactly at that mark holds its stamps if anywhere. *)
let test_a_turn_closed_after_a_purge_keeps_its_mark =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  start base_path;
  reset base_path (Turn_log.Announced Turn_log.Recovered);
  ask history 1;
  reply history 1;
  answered base_path 1;
  close_turn ~after:(mark_at 4) base_path 1 Turn_log.Completed;
  (match bridged_after base_path ~first_message:4 ~tail_messages:[] with
   | Bridge.Bridged messages ->
     check (list string) "a tail from the mark is handed the turn" [ "ask 1"; "reply 1" ]
       (List.map Agent_core.Types.text_of_message messages)
   | Bridge.Whole_history_required reason ->
     fail (Bridge.whole_history_required_to_string reason));
  match bridged_after base_path ~first_message:5 ~tail_messages:[] with
  | Bridge.Whole_history_required (Bridge.Closed_before_base { closed_messages; _ }) ->
    check int "a tail past the mark is sent to the whole history" 4 closed_messages
  | Bridge.Whole_history_required
      ( Bridge.Closed_on_another_trace _ | Bridge.Recovered_since_close _
      | Bridge.Head_replaced_since_last_line _ ) ->
    fail "the turn closed after the purge on this trace"
  | Bridge.Bridged (_ : Agent_core.Types.message list) ->
    fail "a tail past the mark bridged the turn"
;;

let () =
  run
    "keeper_turn_bridge_turn_log"
    [ ( "turn bridge"
      , [ test_case "agent core takes over after official turns" `Quick test_agent_core_takes_over
        ; test_case "a session resumes after another session" `Quick
            test_resume_after_another_session
        ; test_case "a counted reset drops earlier turns" `Quick test_counted_reset
        ; test_case "an undecodable turn log line refuses" `Quick test_undecodable_line
        ; test_case "a session without a ledger line" `Quick test_session_without_a_ledger_line
        ; test_case "each turn once, in the order it first closed" `Quick
            test_each_turn_once_in_closing_order
        ; test_case "a tail is handed what the whole history is" `Quick
            test_a_tail_bridges_as_the_whole_history
        ; test_case "a recovering purge sends a tail to the whole history" `Quick
            test_a_recovering_purge_sends_a_tail_to_the_whole_history
        ; test_case "a turn closed after a purge keeps its mark" `Quick
            test_a_turn_closed_after_a_purge_keeps_its_mark
        ] )
    ]
;;
