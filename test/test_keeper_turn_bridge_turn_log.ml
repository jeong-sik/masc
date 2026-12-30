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

let with_workspace_env f () =
  let base_path = Filename.temp_file "turn-bridge-turn-log" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path)
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs (fun () -> f env base_path)
;;

let with_workspace f = with_workspace_env (fun _env base_path -> f base_path)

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

let ask ?text history n =
  Keeper_context_runtime.persist_message
    ~keeper_name
    ~turn_ref:(turn n)
    ~source:Keeper_types_support.Direct_user
    history
    (Agent_core.Types.user_msg (Option.value text ~default:(Printf.sprintf "ask %d" n)))
;;

let reply ?text history n =
  Keeper_context_runtime.persist_message
    ~keeper_name
    ~turn_ref:(turn n)
    ~source:Keeper_types_support.Direct_assistant
    history
    (Agent_core.Types.assistant_msg (Option.value text ~default:(Printf.sprintf "reply %d" n)))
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

(* The client can fail after a tool returned. Both the previous session
   and an Agent Core takeover must see what happened before that failure. *)
let test_command_before_client_failure =
  with_workspace
  @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let meta =
    match Masc_test_deps.meta_of_json_fixture
            (`Assoc [ "name", `String keeper_name; "trace_id", `String trace_id ]) with
    | Ok value -> value
    | Error error -> fail error
  in
  let history = history base_path in
  let result = Keeper_command_result.Process (Unix.WEXITED 17) in
  let detail : Keeper_agent_result.tool_call_detail =
    { tool_name = "Execute"; provider = "fixture"; execution_outcome = Tool_result.Ok
    ; command_result = Some result; typed_outcome = None; latency_ms = 1.; task_id = None
    ; route_evidence = Some (`Assoc [ "output", `String "private" ])
    ; input_fingerprint = None; output_fingerprint = None }
  in
  start base_path;
  ask history 1;
  reply history 1;
  answered ~session:session_a base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  ask history 2;
  Keeper_agent_run_finalize_response.record_errored_official_turn
    ~config ~meta ~turn_ref:(turn 2) ~session:history ~tool_observations:[ detail ];
  close_turn base_path 2 Turn_log.Errored;
  let check_handoff text =
    let open Yojson.Safe.Util in
    let facts =
      match String.index_opt text '{', String.rindex_opt text '}' with
      | Some first, Some last when first < last ->
        String.sub text first (last - first + 1) |> Yojson.Safe.from_string
      | _ -> fail "command facts did not reach the next client"
    in
    check (list string) "only the call and command facts cross the boundary"
      [ "call_outcome"; Keeper_command_result.key ] (List.sort String.compare (keys facts));
    check string "the call returned" "ok" (member "call_outcome" facts |> to_string);
    check bool "the command exited with a nonzero status" true
      (Keeper_command_result.of_evidence ~tool:"tool_execute" (Some facts) = Some result)
  in
  (match handoff_text base_path session_a with
   | Some text -> check_handoff text
   | None -> fail "no resume handoff after a failed client turn");
  match List.rev (bridged_texts base_path ~existing_messages:[]) with
  | note :: _ -> check_handoff note
  | [] -> fail "no messages on takeover"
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

(* A turn that used tools is handed over as it was said: what was asked, then
   the replies, with the tools under the last one. The tools of a turn that
   never replied come after all that was asked. *)
let test_a_turn_with_tools_keeps_its_order =
  with_workspace
  @@ fun base_path ->
  let history = history base_path in
  let use_a_tool n =
    Keeper_context_runtime.persist_tool_observation
      ~keeper_name
      ~turn_ref:(turn n)
      history
      ~tool_name:"masc_tasks"
      ~outcome:Tool_result.Ok
  in
  let note n =
    Printf.sprintf
      "[Official-client turn %s tool observations: masc_tasks (ok)]"
      (Ids.Turn_ref.to_string (turn n))
  in
  let said (message : Agent_core.Types.message) =
    ( Agent_core.Types.role_to_string message.role
    , List.map
        (fun block -> String.trim (Agent_core.Types.text_of_content [ block ]))
        message.content )
  in
  start base_path;
  ask history 1;
  use_a_tool 1;
  reply history 1;
  answered base_path 1;
  close_turn base_path 1 Turn_log.Completed;
  ask history 2;
  use_a_tool 2;
  answered base_path 2;
  close_turn base_path 2 Turn_log.Errored;
  use_a_tool 3;
  answered base_path 3;
  close_turn base_path 3 Turn_log.Errored;
  ask history 4;
  reply history 4;
  use_a_tool 4;
  reply ~text:"last reply 4" history 4;
  answered base_path 4;
  close_turn base_path 4 Turn_log.Completed;
  ask history 5;
  ask ~text:"ask 5 again" history 5;
  use_a_tool 5;
  answered base_path 5;
  close_turn base_path 5 Turn_log.Errored;
  match bridged base_path ~existing_messages:[] with
  | Error error -> fail (Bridge.bridge_load_error_to_string error)
  | Ok messages ->
    check
      (list (pair string (list string)))
      "each turn's question comes before its answer"
      [ "user", [ "ask 1" ]
      ; "assistant", [ "reply 1"; note 1 ]
      ; "user", [ "ask 2" ]
      ; "assistant", [ note 2 ]
      ; "user", [ "[Official-client turn]" ]
      ; "assistant", [ note 3 ]
      ; "user", [ "ask 4" ]
      ; "assistant", [ "reply 4" ]
      ; "assistant", [ "last reply 4"; note 4 ]
      ; "user", [ "ask 5" ]
      ; "user", [ "ask 5 again" ]
      ; "assistant", [ note 5 ]
      ]
      (List.map said messages)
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
  (* The log is read back to here. *)
  close_turn ~own:saved_head ~after:(mark_at 2) base_path 90 Turn_log.Completed;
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
  close_turn ~own:saved_head ~after:(mark_at 2) base_path 90 Turn_log.Completed;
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

(* ---- Records whose marks are where the files are ---- *)

let session_dir base_path =
  Filename.concat (Keeper_fs.session_store_path_for_base_path base_path) trace_id
;;

let history_path base_path file = Keeper_turn_fragments.path ~session_dir:(session_dir base_path) file
let size path = Option.value (Fs_compat.file_size path) ~default:0

let mark_now base_path : Turn_log.mark =
  { mark with
    history_bytes = size (history_path base_path Keeper_turn_fragments.Main)
  ; internal_bytes = size (history_path base_path Keeper_turn_fragments.Internal)
  }
;;

(* [json] as a line at the end of the file. Answers where it starts. *)
let add_line path json =
  let at = size path in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_creat; Open_binary ]
    0o600
    path
    (fun channel -> Out_channel.output_string channel (Yojson.Safe.to_string json ^ "\n"));
  at
;;

let add_log_line base_path line = add_line (log_path base_path) (Keeper_turn_log_codec.to_json line)

let say base_path file ~role n text =
  add_line
    (history_path base_path file)
    (`Assoc
        [ "ts_unix", `Float 1.0
        ; "turn_ref", `String (Ids.Turn_ref.to_string (turn n))
        ; "kind", `String "message"
        ; "role", `String role
        ; "origin", `String "conversation"
        ; "content_blocks", `List [ `Assoc [ "type", `String "text"; "text", `String text ] ]
        ])
;;

let opened_line ~turn_ref ~baseline =
  Turn_log.Opened
    { at = 2.0; turn_ref; runtime = "fixture"; task = Turn_log.No_task; stimuli = []; baseline }
;;

let closed_line ~opened ~after ~own outcome =
  Turn_log.Closed { turn = opened; at = 3.0; outcome; after; unattributed = []; own }
;;

let start_record base_path =
  add_log_line base_path (Turn_log.Log_started { id = Turn_log.Log_id.fresh (); at = 1.0; mark })
;;

(* Where a turn's lines start. *)
type written =
  { opened : int
  ; closed : int
  ; asked : int
  ; replied : int
  }

(* A turn as it writes itself: [Opened], what was said, the ledger line when
   an official client answered it, [Closed]. *)
let write_turn ?baseline ?client ?(own = []) base_path n =
  let baseline = Option.value baseline ~default:(mark_now base_path) in
  let opened = add_log_line base_path (opened_line ~turn_ref:(turn n) ~baseline) in
  let asked = say base_path Keeper_turn_fragments.Main ~role:"user" n (Printf.sprintf "ask %d" n) in
  let replied =
    say base_path Keeper_turn_fragments.Internal ~role:"assistant" n (Printf.sprintf "reply %d" n)
  in
  Option.iter (fun session -> answered ?session base_path n) client;
  let closed =
    add_log_line base_path
      (closed_line ~opened ~after:(mark_now base_path) ~own Turn_log.Completed)
  in
  { opened; closed; asked; replied }
;;

let delete_session_files base_path =
  List.iter
    (fun file ->
       let path = history_path base_path file in
       if Sys.file_exists path then Sys.remove path)
    [ Keeper_turn_fragments.Main; Keeper_turn_fragments.Internal ]
;;

(* The line that starts at [at], made one that does not decode. *)
let spoil path ~at =
  Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun channel ->
    Out_channel.seek channel (Int64.of_int at);
    Out_channel.output_char channel 'x')
;;

(* (g) The turn that settles an answer is the first one read. A line before it
   that does not decode refuses nothing; one from it on refuses. The history
   is read from where the first turn to carry opened, by the same rule. *)
let test_only_a_line_that_is_read_refuses =
  with_workspace
  @@ fun base_path ->
  let record name =
    let base_path = Filename.concat base_path name in
    let (_ : int) = start_record base_path in
    let first = write_turn ~client:(Some session_a) base_path 1 in
    let saved = write_turn ~own:saved_head base_path 2 in
    let last = write_turn ~client:(Some session_b) base_path 3 in
    base_path, first, saved, last
  in
  let log_line_refused what base_path ~at =
    match bridged base_path ~existing_messages:[] with
    | Error (Bridge.Turn_log_refused (Bridge.Line_undecodable { offset; _ })) -> check int what at offset
    | Error error -> failf "%s: %s" what (Bridge.bridge_load_error_to_string error)
    | Ok (_ : Agent_core.Types.message list) -> failf "%s was passed over" what
  in
  let carried = [ "ask 3"; "reply 3" ] in
  let base_path, first, (_ : written), (_ : written) = record "before-the-save" in
  spoil (log_path base_path) ~at:first.closed;
  spoil (history_path base_path Keeper_turn_fragments.Main) ~at:first.asked;
  spoil (history_path base_path Keeper_turn_fragments.Internal) ~at:first.replied;
  check (list string) "broken lines before the last save" carried
    (bridged_texts base_path ~existing_messages:[]);
  let base_path, (_ : written), saved, (_ : written) = record "the-save" in
  spoil (log_path base_path) ~at:saved.opened;
  log_line_refused "the line that opened the last save" base_path ~at:saved.opened;
  let base_path, (_ : written), (_ : written), last = record "after-the-save" in
  spoil (log_path base_path) ~at:last.closed;
  log_line_refused "a line after the last save" base_path ~at:last.closed;
  let base_path, (_ : written), (_ : written), last = record "a-carried-line" in
  spoil (history_path base_path Keeper_turn_fragments.Main) ~at:last.asked;
  (match bridged base_path ~existing_messages:[] with
   | Error (Bridge.Fragment_line_unreadable { file = Keeper_turn_fragments.Main; offset; _ }) ->
     check int "the carried turn's broken line" last.asked offset
   | Error error -> fail (Bridge.bridge_load_error_to_string error)
   | Ok (_ : Agent_core.Types.message list) -> fail "a carried turn's broken line was passed over");
  let base_path, first, (_ : written), (_ : written) = record "before-the-cursor" in
  let (_ : written) = write_turn ~client:(Some session_a) base_path 4 in
  let (_ : written) = write_turn ~client:(Some session_b) base_path 5 in
  spoil (log_path base_path) ~at:first.opened;
  match handoff_text base_path session_a with
  | Some text ->
    check (pair bool bool) "a broken line before the session's last turn" (true, false)
      (contains text "ask 5", contains text "ask 3")
  | None -> fail "session A was not told turn 5"
;;

(* (h) A mark that counts another session's files says nothing of this
   trace's: they are read from the start. A mark no line of the file starts at
   is refused. *)
let test_a_mark_says_where_the_history_is_read_from =
  with_workspace
  @@ fun base_path ->
  let (_ : int) = start_record base_path in
  let (_ : written) = write_turn ~own:saved_head base_path 1 in
  let far = 1_000_000 in
  let (_ : written) =
    write_turn ~client:None base_path 2
      ~baseline:{ mark with session = "another-session"; history_bytes = far; internal_bytes = far }
  in
  check (list string) "another session's mark" [ "ask 2"; "reply 2" ]
    (bridged_texts base_path ~existing_messages:[]);
  let (_ : written) = write_turn ~own:saved_head base_path 3 in
  let (_ : written) = write_turn ~client:None base_path 4 ~baseline:{ mark with history_bytes = far } in
  match bridged base_path ~existing_messages:[] with
  | Error (Bridge.Fragment_store_unreadable { file = Keeper_turn_fragments.Main; _ }) -> ()
  | Error error -> fail (Bridge.bridge_load_error_to_string error)
  | Ok (_ : Agent_core.Types.message list) -> fail "a mark past the end of the file was read"
;;

(* Deleting the session while a turn is open starts its files again: the turns
   after it write where the open one's mark no longer says. *)
let test_a_session_deleted_under_an_open_turn =
  with_workspace
  @@ fun base_path ->
  let (_ : int) = start_record base_path in
  let (_ : written) = write_turn ~own:saved_head base_path 1 in
  let before = mark_now base_path in
  let opened = add_log_line base_path (opened_line ~turn_ref:(turn 2) ~baseline:before) in
  let (_ : int) = say base_path Keeper_turn_fragments.Main ~role:"user" 2 "ask 2" in
  answered base_path 2;
  delete_session_files base_path;
  let after = mark_now base_path in
  let (_ : int) =
    add_log_line base_path
      (Turn_log.Reset
         { at = 4.0; cause = Turn_log.Announced Turn_log.Cleared; before; after; closed_before = [] })
  in
  let (_ : int) =
    add_log_line base_path (closed_line ~opened ~after ~own:[] Turn_log.Close_missing)
  in
  let (_ : written) = write_turn ~client:(Some session_a) base_path 3 in
  check (list string) "what the new files hold" [ "ask 3"; "reply 3" ]
    (bridged_texts base_path ~existing_messages:[])
;;

(* (i) The turn that settles the answer can lie more lines back than one
   locked read takes. *)
let test_the_answer_lies_past_one_locked_read =
  with_workspace
  @@ fun base_path ->
  let (_ : int) = start_record base_path in
  let (_ : written) = write_turn ~client:(Some session_a) base_path 1 in
  let (_ : written) = write_turn ~own:saved_head base_path 2 in
  (* A turn writes two lines. *)
  let since = List.init ((Keeper_turn_log_store.scan_window_rows / 2) + 1) (fun index -> index + 3) in
  List.iter
    (fun n ->
       let (_ : written) = write_turn ~client:None base_path n in
       ())
    since;
  check (list string) "every turn since the save"
    (List.concat_map (fun n -> [ Printf.sprintf "ask %d" n; Printf.sprintf "reply %d" n ]) since)
    (bridged_texts base_path ~existing_messages:[])
;;

(* ---- Records made at random ---- *)

(* What a record holds, as the rules of §11.8 see it. Turns are numbered
   across traces, and a restart is a counted reset of this trace. *)
type happening =
  | Opens of int
  | Closes of
      { n : int
      ; mine : bool (* A turn of this trace. *)
      ; official : bool (* The ledger names it. *)
      ; outcome : Turn_log.outcome
      ; owns : bool
      }
  | Restarts

(* The rules, followed from the first line on. *)
let pending_by_the_rule happenings =
  List.fold_left
    (fun pending happening ->
       match happening with
       | Restarts -> []
       | Closes { n; mine = true; official = true; _ } -> pending @ [ n ]
       | Closes { mine = true; official = false; owns; outcome; _ }
         when owns || List.mem outcome Turn_log.[ Completed; Rolled_over ] -> []
       | Closes _ | Opens (_ : int) -> pending)
    []
    happenings
;;

let told_by_the_rule ~cursor happenings =
  List.fold_left
    (fun told happening ->
       match told, happening with
       | (None | Some _), Opens n when n = cursor -> Some []
       | Some _, Restarts -> Some []
       | Some told, Closes { n; mine = true; official; owns; outcome }
         when n <> cursor
              && (official || owns
                  || List.mem outcome Turn_log.[ Completed; Stale_save; Rolled_over ]) ->
         Some (told @ [ n ])
       | (None | Some _), (Opens _ | Restarts | Closes _) -> told)
    None
    happenings
;;

let outcomes =
  Turn_log.
    [| Completed; Rolled_over; Errored; Cancelled; Save_failed; Stale_save; Close_missing
     ; Process_exited
    |]
;;

(* A record of [turns] turns, one in [agent_core_in] of them not answered by
   an official client. After every line of the log, what Agent Core is handed
   and what each session is told are what the rules say. *)
let check_random_record base_path ~seed ~turns ~agent_core_in =
  let state = Random.State.make [| seed |] in
  let one_in n = Random.State.int state n = 0 in
  let happenings_rev = ref [] in
  let happened happening = happenings_rev := happening :: !happenings_rev in
  (* The last turn each session settled. *)
  let cursors = ref [] in
  (* What each turn said, the last line first, as a role and a text. *)
  let said_rev = Hashtbl.create turns in
  let said n = List.rev (Option.value (Hashtbl.find_opt said_rev n) ~default:[]) in
  let lines = ref 0 in
  let compare_answers () =
    let happenings = List.rev !happenings_rev in
    let what text = Printf.sprintf "seed %d, %d lines: %s" seed !lines text in
    check (list string) (what "handed to Agent Core")
      (List.concat_map (fun n -> List.map snd (said n)) (pending_by_the_rule happenings))
      (bridged_texts base_path ~existing_messages:[]);
    List.iter
      (fun (name, session) ->
         let expected =
           match List.assoc_opt session !cursors with
           | None -> []
           | Some cursor ->
             List.concat_map
               (fun n ->
                  match said n with
                  | [] -> []
                  | (_ : string * string) :: _ as said ->
                    Printf.sprintf "[Turn %s]" (Ids.Turn_ref.to_string (turn n))
                    :: List.map (fun (role, text) -> role ^ ": " ^ text) said)
               (Option.get (told_by_the_rule ~cursor happenings))
         in
         let told =
           match handoff_text base_path session with
           | None -> []
           | Some text ->
             List.filter
               (fun line ->
                  List.exists
                    (fun prefix -> String.starts_with ~prefix line)
                    [ "[Turn "; "User: "; "Assistant: " ])
               (String.split_on_char '\n' text)
         in
         check (list string) (what ("told to session " ^ name)) expected told)
      [ "A", session_a; "B", session_b ]
  in
  let log line happening =
    let at = add_log_line base_path line in
    incr lines;
    Option.iter happened happening;
    compare_answers ();
    at
  in
  let mark_of ~mine =
    if mine
    then mark_now base_path
    else { mark with trace = "other-trace"; session = "other-trace"; history_bytes = 7 }
  in
  let maybe_reset () =
    let reset = one_in 25 in
    if reset
    then (
      let mine = not (one_in 4) in
      let recovered = one_in 3 in
      let before = mark_now base_path in
      let deleted = mine && (not recovered) && one_in 2 in
      if deleted
      then (
        delete_session_files base_path;
        Hashtbl.reset said_rev);
      let cause =
        if recovered
        then Turn_log.Announced Turn_log.Recovered
        else if deleted
        then Turn_log.Announced Turn_log.Cleared
        else Turn_log.Unannounced
      in
      let (_ : int) =
        log
          (Turn_log.Reset { at = 4.0; cause; before; after = mark_of ~mine; closed_before = [] })
          (if mine && not recovered then Some Restarts else None)
      in
      ());
    reset
  in
  let speak n =
    List.iter
      (fun (file, role, label, word) ->
         if not (one_in 4)
         then (
           let text = Printf.sprintf "%s %d" word n in
           let (_ : int) = say base_path file ~role n text in
           let earlier = Option.value (Hashtbl.find_opt said_rev n) ~default:[] in
           Hashtbl.replace said_rev n ((label, text) :: earlier)))
      [ Keeper_turn_fragments.Main, "user", "User", "ask"
      ; Keeper_turn_fragments.Main, "assistant", "Assistant", "reply"
      ; Keeper_turn_fragments.Internal, "assistant", "Assistant", "note"
      ]
  in
  let answer_officially ~turn_ref n =
    let session =
      match Random.State.int state 12 with
      | 0 -> Some session_a
      | 1 | 2 | 3 -> Some session_b
      | _ -> None
    in
    (match Bridge.record_client_turn ~base_path ~keeper_name { Bridge.turn_ref; session } with
     | Ok () -> ()
     | Error detail -> fail detail);
    Option.iter
      (fun session -> cursors := (session, n) :: List.remove_assoc session !cursors)
      session
  in
  let (_ : int) = start_record base_path in
  for n = 1 to turns do
    let (_ : bool) = maybe_reset () in
    let mine = not (one_in 8) in
    let official = not (one_in agent_core_in) in
    let turn_ref =
      if mine then turn n else Ids.Turn_ref.make ~trace_id:"other-trace" ~absolute_turn:n
    in
    let opened = log (opened_line ~turn_ref ~baseline:(mark_of ~mine)) (Some (Opens n)) in
    if mine then speak n;
    if official then answer_officially ~turn_ref n;
    let reset = maybe_reset () in
    let owns = (not official) && (not reset) && one_in 2 in
    let outcome = outcomes.(Random.State.int state (Array.length outcomes)) in
    let (_ : int) =
      log
        (closed_line ~opened ~after:(mark_of ~mine) ~own:(if owns then saved_head else []) outcome)
        (Some (Closes { n; mine; official; outcome; owns }))
    in
    ()
  done
;;

(* (j) Read from the end, an answer is the one the rules give from the first
   line on, at every line the record ends at. *)
let test_an_answer_is_the_one_the_whole_record_gives =
  with_workspace
  @@ fun base_path ->
  List.iter
    (fun (seed, agent_core_in) ->
       check_random_record
         (Filename.concat base_path (string_of_int seed))
         ~seed ~turns:100 ~agent_core_in)
    [ 1, 2; 2, 5; 3, 15 ]
;;

(* Jobs a pool worker took whose name ends with [suffix]. Work run in place is
   not counted. *)
let jobs_named suffix =
  let open Yojson.Safe.Util in
  let counted = Pool_wait.to_json () in
  List.concat_map
    (fun lane -> counted |> member lane |> member "by_name" |> to_list)
    [ "read"; "background" ]
  |> List.filter (fun job -> String.ends_with ~suffix (job |> member "name" |> to_string))
  |> List.fold_left (fun sum job -> sum + (job |> member "count" |> to_int)) 0
;;

(* Enough turns that the log decodes in several chunks. *)
let many_turns = 150

(* Each question is answered by one pool job, with what it answers in place:
   the chunks of the log and of the history make no job of their own. *)
let test_each_question_is_one_pool_job =
  with_workspace_env
  @@ fun env base_path ->
  let (_ : int) = start_record base_path in
  let (_ : written) = write_turn ~client:(Some session_a) base_path 1 in
  for n = 2 to many_turns do
    let (_ : written) = write_turn ~client:(Some session_b) base_path n in
    ()
  done;
  check bool "the turn log is longer than one chunk" true
    (size (log_path base_path) > 2 * Private_jsonl_scan.inline_chunk_bytes);
  let whole () = bridged_texts base_path ~existing_messages:[] in
  let tail () =
    match bridged_after ~head_closed_messages:0 base_path ~first_message:0 ~tail_messages:[] with
    | Bridge.Bridged messages -> List.map Agent_core.Types.text_of_message messages
    | Bridge.Whole_history_required reason ->
      fail (Bridge.whole_history_required_to_string reason)
  in
  let resumed () = Option.to_list (handoff_text base_path session_a) in
  let in_place = [ whole (); tail (); resumed () ] in
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let names =
    [ "uncheckpointed_official_turns"
    ; "uncheckpointed_official_turns_after"
    ; "intervening_context_for_official_resume"
    ; "decode_chunk"
    ]
  in
  let before = List.map jobs_named names in
  check (list (list string)) "the pool gives the same answers" in_place
    [ whole (); tail (); resumed () ];
  check (list int) "one job for each question and none for a chunk" [ 1; 1; 1; 0 ]
    (List.map2 (fun name before -> jobs_named name - before) names before)
;;

let () =
  run
    "keeper_turn_bridge_turn_log"
    [ ( "turn bridge"
      , [ test_case "agent core takes over after official turns" `Quick test_agent_core_takes_over
        ; test_case "a session resumes after another session" `Quick
            test_resume_after_another_session
        ; test_case "a failed client turn preserves the command on resume and takeover" `Quick
            test_command_before_client_failure
        ; test_case "a counted reset drops earlier turns" `Quick test_counted_reset
        ; test_case "a turn with tools keeps its order" `Quick
            test_a_turn_with_tools_keeps_its_order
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
        ; test_case "only a line that is read refuses" `Quick test_only_a_line_that_is_read_refuses
        ; test_case "a mark says where the history is read from" `Quick
            test_a_mark_says_where_the_history_is_read_from
        ; test_case "a session deleted under an open turn" `Quick
            test_a_session_deleted_under_an_open_turn
        ; test_case "the answer lies past one locked read" `Quick
            test_the_answer_lies_past_one_locked_read
        ; test_case "an answer is the one the whole record gives" `Quick
            test_an_answer_is_the_one_the_whole_record_gives
        ; test_case "each question is one pool job" `Quick test_each_question_is_one_pool_job
        ] )
    ]
;;
