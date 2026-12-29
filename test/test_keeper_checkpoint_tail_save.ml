(** A Keeper turn that reads only the tail of its checkpoint saves it back
    without losing the messages before the tail: onto the stored head from
    a proof of the tail's base, or after the tail's base otherwise. A head
    that no longer ends a closed turn at the base, a missing head, a missing
    object before the base, or an unreadable segment fails the save and
    leaves the file as it was. *)

open Alcotest
open Masc
module Store = Keeper_checkpoint_store
module Objects = Agent_core.Checkpoint_objects

let () = Server_startup_state.mark_state_ready ()

let keeper = "tail-save-keeper"
let session_id = "session"

let history_retained () =
  File_setting.(read checkpoint_history_retained)

let message role body =
  Agent_core.Types.
    { origin = Llm_provider.Types.Conversation
    ; role
    ; content = [ Text body ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }

(* One turn: a question and its answer. *)
let turn_messages label =
  [ message Agent_core.Types.User (label ^ " asks")
  ; message Agent_core.Types.Assistant (label ^ " answers")
  ]

(* The messages of [count] turns, two a turn. *)
let turns count =
  List.concat_map (fun index -> turn_messages (Printf.sprintf "turn %d" index)) (List.init count Fun.id)

let checkpoint ~turn_count messages =
  Agent_core.Checkpoint.
    { provider_binding = None
    ; version = checkpoint_version
    ; session_id
    ; agent_name = "agent_core-test-runtime"
    ; model = "test-model"
    ; system_prompt = None
    ; messages
    ; usage = Agent_core.Types.empty_usage
    ; turn_count
    ; created_at = 1000.0
    ; tools = []
    ; tool_choice = None
    ; disable_parallel_tool_use = false
    ; temperature = None
    ; top_p = None
    ; top_k = None
    ; min_p = None
    ; reasoning_effort = None
    ; enable_thinking = None
    ; preserve_thinking = None
    ; response_format = Agent_core.Types.Off
    ; cache_system_prompt = false
    ; context = Agent_core.Context.create_sync ()
    ; pending_input = None
    ; working_context = None
    }

let with_session f =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let root = Filename.temp_file "keeper-checkpoint-tail-save" "" in
    Unix.unlink root;
    Unix.mkdir root 0o700;
    let session_dir = Filename.concat root "session" in
    Unix.mkdir session_dir 0o700;
    let rec remove path =
      match Unix.lstat path with
      | { Unix.st_kind = Unix.S_DIR; _ } ->
        Unix.chmod path 0o700;
        Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      | _ -> Unix.unlink path
    in
    Fun.protect ~finally:(fun () -> remove root) (fun () -> f session_dir))

let canonical_path session_dir = Store.agent_core_checkpoint_path ~session_dir ~session_id

let bodies messages =
  List.map
    (fun (message : Agent_core.Types.message) ->
       match message.content with
       | [ Agent_core.Types.Text body ] -> body
       | _ -> "<not one text block>")
    messages

let outcome_to_string = function
  | Ok (Store.Saved { plan_route; _ }) -> "saved " ^ Store.plan_route_label plan_route
  | Ok (Store.Stale_noop _) -> "a stale no-op"
  | Error error -> "refused: " ^ error

(* The Keeper's turns, one message list for the whole test. A proof holds
   the messages it covers by identity, as a Keeper's memory holds them from
   one turn to the next, so each turn's save takes its prefix of this list. A
   list made again for each save would hold other values, and each save
   would rewrite the last closed turn instead of closing a new one. *)
let keeper_turns = turns 70

(* The Keeper's turn [turn_count], saved whole as it closes. *)
let save_turn ~session_dir turn_count =
  match
    Store.save_agent_core_for_keeper ~keeper_name:keeper ~session_dir
      ~history_retained:(history_retained ()) ~boundary:Objects.Turn_closes
      (checkpoint ~turn_count
         (List.filteri (fun index (_ : Agent_core.Types.message) -> index < 2 * turn_count) keeper_turns))
  with
  | Ok (Store.Saved _) -> ()
  | other -> failf "turn %d's whole save was %s" turn_count (outcome_to_string other)

(* The Keeper's first [count] turns. Closed turns end at messages 2, 4, ...
   [2 * count]; from 64 of them on, the first 64 are in a segment. *)
let save_turns ~session_dir count =
  List.iter (save_turn ~session_dir) (List.init count (fun index -> index + 1))

let read_head session_dir =
  let bytes = In_channel.with_open_bin (canonical_path session_dir) In_channel.input_all in
  match Objects.head_of_string bytes with
  | Ok head -> bytes, head
  | Error error -> fail (Objects.load_error_to_string error)

(* Another writer's save of [messages] in place of the Keeper's. *)
let save_other ~session_dir ~turn_count messages =
  match
    Store.save_agent_core_classified ~session_dir ~history_retained:(history_retained ())
      ~boundary:Objects.Turn_closes (checkpoint ~turn_count messages)
  with
  | Ok (Store.Saved _) -> ()
  | other -> failf "the other writer's save was %s" (outcome_to_string other)

let load_tail ~session_dir ~from =
  match Store.load_agent_core_tail_for_save ~keeper_name:keeper ~session_dir ~session_id ~from with
  | Ok tail -> tail
  | Error error -> failf "the tail from %d: %s" from (Store.checkpoint_load_error_to_string error)

(* The tail with [messages] more, as the Keeper's next turn leaves it. *)
let with_messages (tail : Store.tail) messages =
  Store.tail_with_checkpoint tail
    { tail.checkpoint with
      messages = tail.checkpoint.messages @ messages
    ; turn_count = tail.checkpoint.turn_count + 1
    }

let with_turn tail label = with_messages tail (turn_messages label)

let save_tail ~session_dir tail =
  Store.save_agent_core_tail_for_keeper ~keeper_name:keeper ~session_dir
    ~history_retained:(history_retained ()) ~boundary:Objects.Turn_closes tail

let stored_bodies ~session_dir =
  match Store.load_agent_core ~session_dir ~session_id with
  | Ok checkpoint -> bodies checkpoint.messages
  | Error error -> failf "the whole load: %s" (Store.checkpoint_load_error_to_string error)

let check_saved label expected_route outcome =
  check string label ("saved " ^ expected_route) (outcome_to_string outcome)

(* A tail save's outcome names the content of the whole stored history: a
   fresh digest of the whole history decoded from the file, which no kept
   proof covers, and the digest of the stored head. *)
let check_names_the_stored_content ~session_dir label outcome =
  match outcome with
  | Ok (Store.Saved { content_digest; head_digest; _ }) ->
    let bytes, _ = read_head session_dir in
    check string (label ^ ": exact head bytes")
      (Objects.digest_of_bytes bytes :> string) (head_digest :> string);
    (match
       ( Store.load_agent_core_exact_snapshot ~session_dir ~session_id
       , Store.load_agent_core_content_digest ~session_dir ~session_id ~saved_head_digest:head_digest )
     with
     | Ok whole, Ok head ->
       (match
          Store.exact_snapshot_of_value
            ~expected_session_id:(Keeper_id.Trace_id.of_string session_id |> Result.get_ok)
            (Store.exact_snapshot_checkpoint whole)
        with
        | Ok fresh ->
          check string (label ^ ": a fresh digest of the whole history")
            (Agent_core_sha256.to_hex (Store.exact_snapshot_reference fresh).sha256)
            (Agent_core_sha256.to_hex content_digest)
        | Error error -> failf "%s: %s" label (Store.checkpoint_ref_load_error_to_string error));
       check string (label ^ ": the stored head's") (Agent_core_sha256.to_hex head)
         (Agent_core_sha256.to_hex content_digest)
     | Error error, _ | _, Error error ->
       failf "%s: %s" label (Store.checkpoint_ref_load_error_to_string error))
  | Ok (Store.Stale_noop _) | Error _ -> failf "%s: the save did not save" label

let check_refused label expected outcome =
  check string label ("refused: " ^ expected) (outcome_to_string outcome)

let after_base_refused refusal =
  "checkpoint tail cannot follow the stored head: "
  ^ Objects.after_base_error_to_string (Objects.After_base_refused refusal)

(* The tail from message 6 of five turns starts at the turn boundary there,
   and two saves of it in a row go onto the head they read and wrote. The
   whole history keeps the turns before the tail. *)
let test_a_tail_saved_onto_its_head_keeps_the_messages_before_it () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:7 in
    check int "the tail's base is the turn boundary at or before message 7" 6
      tail.base.base_messages;
    check (list string) "the tail holds the messages after its base"
      (List.filteri (fun index _ -> index >= 6) (bodies (turns 5)))
      (bodies tail.checkpoint.messages);
    let next = with_turn tail "turn 5" in
    let outcome = save_tail ~session_dir next in
    check_saved "the tail's save" "onto_head" outcome;
    check_names_the_stored_content ~session_dir "the tail's save onto its head" outcome;
    check (list string) "the files hold every turn" (bodies (turns 6)) (stored_bodies ~session_dir);
    check_saved "the save after it" "onto_head" (save_tail ~session_dir (with_turn next "turn 6"));
    check (list string) "the files hold every turn after the second save" (bodies (turns 7))
      (stored_bodies ~session_dir))

(* Another writer saved after the tail was read, so the tail's proof names a
   head that is gone. The save goes after the tail's base in the head the
   other writer left: the turns before the base stay, and the other writer's
   turn the tail does not hold is replaced, as a whole save replaces it. The
   proof of that head is kept for the next save. *)
let test_a_tail_saved_after_another_writer_keeps_the_messages_before_its_base () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:6 in
    save_other ~session_dir ~turn_count:5 (turns 5 @ turn_messages "the other writer");
    let next = with_turn tail "turn 5" in
    let outcome = save_tail ~session_dir next in
    check_saved "the tail's save after the other writer" "after_base:not_proven" outcome;
    check_names_the_stored_content ~session_dir "the tail's save after its base" outcome;
    check (list string) "the files hold the turns before the base and the tail's" (bodies (turns 6))
      (stored_bodies ~session_dir);
    check_saved "the save after it" "onto_head" (save_tail ~session_dir (with_turn next "turn 6")))

(* A tail whose proof was forgotten is saved after its base too. *)
let test_a_tail_saved_without_a_proof_keeps_the_messages_before_its_base () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:4 in
    Store.forget_turn_proofs ~session_root:(Filename.dirname session_dir) ~keeper_name:keeper;
    check_saved "the tail's save without a proof" "after_base:no_proof"
      (save_tail ~session_dir (with_turn tail "turn 5"));
    check (list string) "the files hold every turn" (bodies (turns 6)) (stored_bodies ~session_dir))

(* The head another writer left ends no closed turn at the tail's base. The
   save fails and the other writer's history stays. *)
let test_a_tail_whose_base_is_gone_from_the_head_is_refused () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:6 in
    let replaced =
      List.concat_map (fun index -> turn_messages (Printf.sprintf "replaced %d" index)) (List.init 4 Fun.id)
    in
    save_other ~session_dir ~turn_count:5 replaced;
    check_refused "the tail's save" (after_base_refused Objects.Base_not_in_head)
      (save_tail ~session_dir (with_turn tail "turn 5"));
    check (list string) "the files hold the other writer's history" (bodies replaced)
      (stored_bodies ~session_dir))

(* With no head stored, a tail past message 0 has nothing to follow. A tail
   from message 0 holds every message and is saved. Both tails were read
   from another session directory holding the same session. *)
let test_a_tail_without_a_stored_head_is_saved_only_from_message_0 () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let past_0 = with_turn (load_tail ~session_dir ~from:6) "turn 5" in
    let from_0 = with_turn (load_tail ~session_dir ~from:0) "turn 5" in
    check int "the second tail starts at message 0" 0 from_0.base.base_messages;
    let empty_dir = Filename.concat (Filename.dirname session_dir) "empty" in
    Unix.mkdir empty_dir 0o700;
    check_refused "a tail from message 6" "checkpoint tail has no stored head to follow"
      (save_tail ~session_dir:empty_dir past_0);
    check bool "no head was written" false (Sys.file_exists (canonical_path empty_dir));
    check_saved "a tail from message 0" "full:no_stored_head" (save_tail ~session_dir:empty_dir from_0);
    check (list string) "the files hold it" (bodies (turns 6)) (stored_bodies ~session_dir:empty_dir))

(* A whole load for a save after the tail's read keeps a proof of message 0
   in place of the tail's. The head has one closed turn, so a plan of the
   tail onto that proof would write the tail alone; the save goes after the
   tail's base instead and keeps the closed turn. *)
let test_a_tail_is_not_planned_onto_a_proof_of_another_base () =
  with_session (fun session_dir ->
    save_turns ~session_dir 1;
    let tail = load_tail ~session_dir ~from:2 in
    (match Store.load_agent_core_for_save ~keeper_name:keeper ~session_dir ~session_id with
     | Ok (_ : Agent_core.Checkpoint.t) -> ()
     | Error error -> failf "the whole load: %s" (Store.checkpoint_load_error_to_string error));
    check_saved "the tail's save" "after_base:not_at_base" (save_tail ~session_dir (with_turn tail "turn 1"));
    check (list string) "the files hold the closed turn and the tail's" (bodies (turns 2))
      (stored_bodies ~session_dir))

(* A tail read does not read the objects before its base. Over a head this
   process has not seen, one missing there is looked for at the save, which
   fails instead of naming it again. With 5 turns the missing bundle is a
   head turn's; with 70 it is in the segment. [counted]: a count of the
   messages parsed the head first, as the heartbeat does after a restart,
   so the tail read finds a summary that has not seen the objects. *)
let missing_bundle_before_the_base ~turn_count ~from ~counted () =
  with_session (fun session_dir ->
    save_turn ~session_dir 1;
    let first_bundle =
      match (snd (read_head session_dir)).history.turns with
      | turn :: _ -> turn.bundle
      | [] -> fail "the first saved turn left no closed turn in the head"
    in
    List.iter (save_turn ~session_dir) (List.init (turn_count - 1) (fun index -> index + 2));
    let bytes, head = read_head session_dir in
    check bool "the head names a segment exactly when it has 64 closed turns" (turn_count >= 64)
      (Option.is_some head.history.segment);
    Unix.unlink (Keeper_checkpoint_object_store.path ~session_dir first_bundle);
    (* The same bytes in a file this process has not read. *)
    (match Fs_compat.save_file_atomic (canonical_path session_dir) bytes with
     | Ok () -> ()
     | Error detail -> fail detail);
    if counted
    then (
      match Store.canonical_message_count ~session_dir ~session_id with
      | Ok (Some count) -> check int "the count parsed the head" (2 * turn_count) count
      | Ok None -> fail "the count found no head"
      | Error error -> failf "the count: %s" (Store.checkpoint_load_error_to_string error));
    let tail = load_tail ~session_dir ~from in
    check_refused "the tail's save" (after_base_refused Objects.Base_objects_absent)
      (save_tail ~session_dir (with_turn tail "the next turn"));
    check string "the head is the one before the save" bytes (fst (read_head session_dir)))

(* The segment the stored head ends with is gone after the tail's read. The
   save, planned after the base without a proof, cannot read the head and
   fails. *)
let test_a_tail_over_an_unreadable_segment_is_refused () =
  with_session (fun session_dir ->
    save_turns ~session_dir 70;
    let tail = load_tail ~session_dir ~from:136 in
    let bytes, head = read_head session_dir in
    let last_segment =
      match head.history.segment with
      | Some segment -> segment.segment
      | None -> fail "70 saved turns left no segment"
    in
    Store.forget_turn_proofs ~session_root:(Filename.dirname session_dir) ~keeper_name:keeper;
    Unix.unlink (Keeper_checkpoint_object_store.path ~session_dir last_segment);
    let outcome = outcome_to_string (save_tail ~session_dir (with_turn tail "turn 70")) in
    check bool
      ("the tail's save names the unreadable head, not " ^ outcome)
      true
      (String.starts_with ~prefix:"refused: existing checkpoint unreadable: " outcome);
    check string "the head is the one before the save" bytes (fst (read_head session_dir)))

(* A tool call whose input repeats a key cannot be encoded. The tail's save
   drops it and stores the copy, after the tail's base, as a whole save does
   (#31677). *)
let test_an_unencodable_tail_is_saved_as_its_recovery_copy () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:6 in
    let call =
      Agent_core.Types.
        { origin = Llm_provider.Types.Conversation
        ; role = Assistant
        ; content =
            [ ToolUse
                { id = "call-1"
                ; name = "Execute"
                ; input = `Assoc [ ("cmd", `String "a"); ("cmd", `String "b") ]
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
    in
    let input_of_last (messages : Agent_core.Types.message list) =
      match List.rev messages with
      | { content = [ Agent_core.Types.ToolUse { input; _ } ]; _ } :: _ -> Yojson.Safe.to_string input
      | _ -> fail "the last message is not the call"
    in
    let outcome = save_tail ~session_dir (with_messages tail [ message Agent_core.Types.User "run it"; call ]) in
    check_saved "the tail's save" "after_base:unencodable" outcome;
    check (list string) "the files hold the turns before the base, the tail's and the call"
      (bodies (turns 5) @ [ "run it"; "<not one text block>" ])
      (stored_bodies ~session_dir);
    match outcome, Store.load_agent_core ~session_dir ~session_id with
    | Ok (Store.Saved { checkpoint = saved; _ }), Ok stored ->
      check bool "the saved copy dropped the repeated key" false
        (String.equal (input_of_last [ call ]) (input_of_last saved.messages));
      check string "the outcome names the copy the files hold" (input_of_last stored.messages)
        (input_of_last saved.messages)
    | _ -> fail "the save or the whole load did not answer")

(* The mask of the chat rows is for who reads the chat. The history a turn goes
   on from holds the command as the model sent it. The value is fake. *)
let test_the_saved_history_keeps_the_command_it_ran () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:6 in
    let input = `Assoc [ "command", `String "tool --password not-a-real-value && echo after" ] in
    let call =
      { (message Agent_core.Types.Assistant "") with
        content = [ Agent_core.Types.ToolUse { id = "call-1"; name = "Execute"; input } ]
      }
    in
    (match save_tail ~session_dir (with_messages tail [ message Agent_core.Types.User "run it"; call ]) with
     | Ok (Store.Saved _) -> ()
     | outcome -> failf "the save: %s" (outcome_to_string outcome));
    match Store.load_agent_core ~session_dir ~session_id with
    | Error _ -> fail "the whole load did not answer"
    | Ok stored ->
      (match List.rev stored.messages with
       | { content = [ Agent_core.Types.ToolUse { input = kept; _ } ]; _ } :: _ ->
         check string "the command is the one the model sent" (Yojson.Safe.to_string input)
           (Yojson.Safe.to_string kept)
       | _ -> fail "the last message is not the call"))

let expected_session_id () = Keeper_id.Trace_id.of_string session_id |> Result.get_ok

(* The stored history's reference, from the whole load. *)
let whole_reference ~session_dir =
  match Store.load_agent_core_exact_snapshot ~session_dir ~session_id with
  | Ok whole -> Agent_core_sha256.to_hex (Store.exact_snapshot_reference whole).sha256
  | Error error -> failf "the whole load: %s" (Store.checkpoint_ref_load_error_to_string error)

let tail_snapshot tail =
  match Store.exact_snapshot_of_tail ~expected_session_id:(expected_session_id ()) tail with
  | Ok snapshot -> snapshot
  | Error error -> failf "the tail's snapshot: %s" (Store.tail_reference_error_to_string error)

let tail_reference tail =
  Agent_core_sha256.to_hex (Store.exact_tail_snapshot_reference (tail_snapshot tail)).sha256

(* The tail's save stores a recovery copy whose messages are new values,
   which the tail's read proof does not hold. The tail as saved, proven by
   the save's written proof, names the history the files hold. *)
let test_a_tail_saved_as_its_recovery_copy_is_named_by_its_save () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:6 in
    let call =
      Agent_core.Types.
        { origin = Llm_provider.Types.Conversation
        ; role = Assistant
        ; content =
            [ ToolUse
                { id = "call-1"
                ; name = "Execute"
                ; input = `Assoc [ ("cmd", `String "a"); ("cmd", `String "b") ]
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
    in
    let next = with_messages tail [ message Agent_core.Types.User "run it"; call ] in
    match save_tail ~session_dir next with
    | Ok (Store.Saved { checkpoint = stored; written; _ }) ->
      (match Store.exact_snapshot_of_tail ~expected_session_id:(expected_session_id ())
               (Store.tail_with_checkpoint tail stored) with
       | Error Store.Tail_not_proven -> ()
       | Error error -> failf "the copy under the read proof: %s" (Store.tail_reference_error_to_string error)
       | Ok (_ : Store.exact_tail_snapshot) -> fail "the read proof held the copy's new messages");
      check string "the tail as saved" (whole_reference ~session_dir)
        (tail_reference (Store.tail_as_saved tail stored written))
    | other -> failf "the tail's save was %s" (outcome_to_string other))

(* The store kept no proof when the tail was read and keeps none by the time
   the turn names it. The tail's reference still names the whole stored
   history: as read, and with the turn's messages, the history its save then
   writes. *)
let test_a_tail_reference_names_the_whole_history_from_its_own_proof () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let forget () = Store.forget_turn_proofs ~session_root:(Filename.dirname session_dir) ~keeper_name:keeper in
    (* Read with no proof kept, the tail's proof is over the stored bytes
       until its first reference confirms it. *)
    forget ();
    let tail = load_tail ~session_dir ~from:6 in
    forget ();
    check string "the tail as read" (whole_reference ~session_dir) (tail_reference tail);
    let next = with_turn tail "turn 5" in
    let reference = tail_reference next in
    check_saved "the tail's save" "after_base:no_proof" (save_tail ~session_dir next);
    check string "the tail with the turn's messages" (whole_reference ~session_dir) reference)

(* A tail's retained head and persisted head hold the whole history: the
   canonical's messages before the base, then the tail's. The canonical
   stays as it was. *)
let test_a_tail_retained_or_persisted_holds_the_whole_history () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let snapshot = tail_snapshot (with_turn (load_tail ~session_dir ~from:6) "turn 5") in
    let reference = Store.exact_tail_snapshot_reference snapshot in
    (match Store.require_confirmed_installation (Store.retain_exact_tail_snapshot ~session_dir snapshot) with
     | Ok retained ->
       check bool "the retained reference" true (Keeper_checkpoint_ref.equal reference retained)
     | Error (_ : Store.checkpoint_installation) -> fail "the tail's retain was not confirmed");
    (match Store.load_retained_exact_snapshot ~session_dir ~reference with
     | Ok retained ->
       check (list string) "the retained head holds every turn" (bodies (turns 6))
         (bodies (Store.exact_snapshot_messages retained))
     | Error error -> failf "the retained load: %s" (Store.checkpoint_cas_error_to_string error));
    (match Store.persist_exact_tail_snapshot ~session_dir snapshot with
     | Error error -> failf "the tail's persist: %s" (Store.persist_error_to_string error)
     | Ok bytes ->
       (match Store.exact_snapshot_of_head_bytes ~session_dir ~expected_session_id:(expected_session_id ()) bytes with
        | Ok persisted ->
          check bool "the persisted reference" true
            (Keeper_checkpoint_ref.equal reference (Store.exact_snapshot_reference persisted));
          check (list string) "the persisted head holds every turn" (bodies (turns 6))
            (bodies (Store.exact_snapshot_messages persisted))
        | Error error -> failf "the persisted load: %s" (Store.checkpoint_ref_load_error_to_string error)));
    check (list string) "the canonical is unchanged" (bodies (turns 5)) (stored_bodies ~session_dir))

(* A checkpoint that does not begin with the tail's messages as read is not
   a tail of that history: it gets no reference. A tail whose base is gone
   from the canonical is not retained. *)
let test_a_tail_off_its_read_or_its_base_is_refused () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let tail = load_tail ~session_dir ~from:6 in
    let rewritten =
      Store.tail_with_checkpoint tail
        { tail.checkpoint with messages = List.tl tail.checkpoint.messages }
    in
    (match Store.exact_snapshot_of_tail ~expected_session_id:(expected_session_id ()) rewritten with
     | Error Store.Tail_not_proven -> ()
     | Error error -> failf "the rewritten tail: %s" (Store.tail_reference_error_to_string error)
     | Ok (_ : Store.exact_tail_snapshot) -> fail "a rewritten tail got a reference");
    let snapshot = tail_snapshot (with_turn tail "turn 5") in
    let replaced =
      List.concat_map (fun index -> turn_messages (Printf.sprintf "replaced %d" index)) (List.init 4 Fun.id)
    in
    save_other ~session_dir ~turn_count:5 replaced;
    match Store.retain_exact_tail_snapshot ~session_dir snapshot with
    | Store.Not_installed { cause = Store.Candidate_not_after_base Objects.Base_not_in_head; _ } -> ()
    | Store.Not_installed { cause; _ } -> failf "the retain: %s" (Store.checkpoint_cas_error_to_string cause)
    | Store.Installed _ -> fail "a tail whose base is gone was retained")

(* The Keeper's first [count] messages, [change]d, retained whole as an
   input wait retains the checkpoint it publishes, and the retained head as
   the head alone names it. *)
let retained_head ?(change = Fun.id) ~session_dir count =
  let value =
    checkpoint ~turn_count:((count + 1) / 2)
      (change (List.filteri (fun index (_ : Agent_core.Types.message) -> index < count) keeper_turns))
  in
  let reference =
    match Keeper_turn_history.exact_snapshot ~expected_session_id:(expected_session_id ()) (Keeper_turn_history.Full value) with
    | Error error -> failf "the snapshot of %d messages: %s" count (Keeper_turn_history.snapshot_error_to_string error)
    | Ok snapshot ->
      (match Store.require_confirmed_installation (Keeper_turn_history.retain ~session_dir snapshot) with
       | Ok reference -> reference
       | Error (_ : Store.checkpoint_installation) -> failf "the retain of %d messages was not confirmed" count)
  in
  match Store.load_retained_head ~session_dir ~reference with
  | Ok (Store.Retained_current head) ->
    check bool "the head names the retained reference" true
      (Keeper_checkpoint_ref.equal reference head.retained_reference);
    check int "the head counts the retained messages" count head.retained_messages;
    (match Objects.plan_save (Objects.create_memo ()) Objects.Turn_continues value with
     | Ok plan ->
       let (_ : int), chain = Objects.head_chain plan.Objects.head in
       check string "the head's chain is over the retained messages" (chain :> string) (head.retained_chain :> string)
     | Error error -> fail (Agent_core.Error.to_string error));
    check bool "the head names no pending input" true (Option.is_none head.retained_pending_input);
    head
  | Ok (Store.Retained_superseded _) -> fail "a current retained head read as superseded"
  | Error error -> failf "the retained head: %s" (Store.checkpoint_cas_error_to_string error)

let shows label ~session_dir history (head : Store.retained_head) =
  match
    Keeper_turn_history.shows_prefix ~session_dir history ~messages:head.retained_messages
      ~chain:head.retained_chain
  with
  | Ok shown -> shown
  | Error error -> failf "%s: %s" label (Store.prefix_error_to_string error)

(* The stored chain over a turn's first messages shows that it continues a
   retained head: for the whole history its turn read, and for a tail whose
   base is before, at or after the retained messages' end, inside a closed
   turn too. It does not show a retained head whose second message differs,
   one longer than the history, or a whole history with no kept proof; a
   tail off its read is not proven. *)
let test_a_turn_continues_a_retained_head_by_its_chain () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let at_boundary = retained_head ~session_dir 6 in
    let inside_a_turn = retained_head ~session_dir 5 in
    let longer = retained_head ~session_dir 12 in
    let differing =
      retained_head ~session_dir 6 ~change:(function
        | first :: (_ : Agent_core.Types.message) :: rest ->
          first :: message Agent_core.Types.Assistant "changed" :: rest
        | messages -> messages)
    in
    let whole =
      match Store.load_agent_core_for_save ~keeper_name:keeper ~session_dir ~session_id with
      | Ok whole -> Keeper_turn_history.Full whole
      | Error error -> failf "the whole load: %s" (Store.checkpoint_load_error_to_string error)
    in
    check bool "the whole history at a turn's end" true (shows "whole" ~session_dir whole at_boundary);
    check bool "the whole history inside a turn" true (shows "whole" ~session_dir whole inside_a_turn);
    check bool "the whole history is shorter than the head" false (shows "whole" ~session_dir whole longer);
    check bool "a head whose second message differs" false (shows "whole" ~session_dir whole differing);
    Store.forget_turn_proofs ~session_root:(Filename.dirname session_dir) ~keeper_name:keeper;
    check bool "the whole history with no kept proof" false (shows "unproven" ~session_dir whole at_boundary);
    List.iter
      (fun from ->
         let tail = Keeper_turn_history.Tail (load_tail ~session_dir ~from) in
         check bool (Printf.sprintf "a tail from %d at a turn's end" from) true
           (shows "tail" ~session_dir tail at_boundary);
         check bool (Printf.sprintf "a tail from %d inside a turn" from) true
           (shows "tail" ~session_dir tail inside_a_turn);
         check bool (Printf.sprintf "a tail from %d is shorter than the head" from) false
           (shows "tail" ~session_dir tail longer);
         check bool (Printf.sprintf "a tail from %d under a differing head" from) false
           (shows "tail" ~session_dir tail differing))
      [ 2; 4; 6; 8 ];
    let tail = load_tail ~session_dir ~from:4 in
    let off_its_read =
      Keeper_turn_history.Tail
        (Store.tail_with_checkpoint tail { tail.checkpoint with messages = List.tl tail.checkpoint.messages })
    in
    match
      Keeper_turn_history.shows_prefix ~session_dir off_its_read ~messages:at_boundary.retained_messages
        ~chain:at_boundary.retained_chain
    with
    | Error Store.Prefix_not_proven -> ()
    | Error error -> failf "the tail off its read: %s" (Store.prefix_error_to_string error)
    | Ok (_ : bool) -> fail "a tail off its read was judged")

(* A continuation retained its head under the trace it stopped on, and the
   canonical it goes on from is read from another. The stored chains show that
   the canonical begins with the retained messages without a read of them, so
   the answer stands when they are gone. When the chains differ the messages
   decide, and a retained head whose messages are gone gives no answer. *)
let test_a_canonical_read_continues_a_retained_head () =
  with_session (fun session_dir ->
    save_turns ~session_dir 5;
    let retained_session_dir = Filename.concat (Filename.dirname session_dir) "earlier" in
    Unix.mkdir retained_session_dir 0o700;
    let stopped_at = retained_head ~session_dir:retained_session_dir 6 in
    let longer = retained_head ~session_dir:retained_session_dir 12 in
    let differing =
      retained_head ~session_dir:retained_session_dir 6 ~change:(function
        | first :: (_ : Agent_core.Types.message) :: rest ->
          first :: message Agent_core.Types.Assistant "changed" :: rest
        | messages -> messages)
    in
    let current =
      match Store.load_agent_core_exact_snapshot ~session_dir ~session_id with
      | Ok current -> current
      | Error error -> failf "the canonical read: %s" (Store.checkpoint_ref_load_error_to_string error)
    in
    let continues = Store.continues_retained ~session_dir current ~retained_session_dir in
    let answers label expected head =
      match continues head with
      | Ok answer -> check bool label expected answer
      | Error error -> failf "%s: %s" label (Store.checkpoint_cas_error_to_string error)
    in
    answers "the canonical begins with the retained messages" true stopped_at;
    answers "the retained head is longer than the canonical" false longer;
    answers "the retained head's second message differs" false differing;
    Fs_compat.remove_tree
      (Filename.concat retained_session_dir Keeper_checkpoint_object_store.dirname);
    answers "the stored chains answer without the retained messages" true stopped_at;
    match continues differing with
    | Error (Store.Source_unavailable _) -> ()
    | Error error -> failf "a differing head without its messages: %s" (Store.checkpoint_cas_error_to_string error)
    | Ok (_ : bool) -> fail "a differing head was judged without its messages")

let test_model_retry_checks_canonical_tool_boundary () =
  with_session (fun session_dir ->
    let module Checkpoints = Keeper_turn_checkpoint in
    let base_path = Filename.dirname session_dir in
    let trace_id = Keeper_id.Trace_id.of_string session_id |> Result.get_ok in
    let place : Keeper_turn_log_recorder.place =
      { keepers_dir = base_path; base_path; keeper_name = keeper; session_dir; session_id }
    in
    let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
    Keeper_turn_log_turn.around ~place ~turn_ref ~runtime:"test-model"
      ~task:Keeper_turn_log.No_task ~stimuli:[] ~succeeded:(fun () -> true)
      (fun turn_log ->
        let owner =
          Checkpoints.create ~base_path ~keeper_name:keeper ~session_dir ~trace_id
            ~turn_id:1 ~turn_log ~source:Checkpoints.Native_continuation
            ~history:(Keeper_turn_history.Full (checkpoint ~turn_count:1 []))
            ~working_context:None ()
        in
        let allowed = Checkpoints.saved_tool_boundary_is_current owner in
        let save stage messages =
          let snapshot : Agent_core.Agent.checkpoint_snapshot =
            { stage; checkpoint = checkpoint ~turn_count:1 messages; turn = 1; timestamp = 0.0 }
          in
          match Checkpoints.sink owner snapshot with
          | Ok () -> ()
          | Error detail -> fail detail
        in
        let call =
          { (message Assistant "") with content =
              [ ToolUse { id = "lookup-1"; name = "lookup"; input = `Assoc [] } ] }
        in
        let tool_result =
          { (message Tool "") with tool_call_id = Some "lookup-1"; content =
              [ ToolResult { tool_use_id = "lookup-1"; content = "tool result"
                           ; outcome = Tool_succeeded; json = None; content_blocks = None } ] }
        in
        let round = [message User "look up a value"; call] in
        check bool "before any save" false (allowed ~turn:1);
        save After_assistant_collected round;
        check bool "after the assistant save" false (allowed ~turn:1);
        save After_tool_results_appended (round @ [tool_result]);
        check bool "after the matching tool result save" true (allowed ~turn:1);
        check bool "wrong model turn" false (allowed ~turn:2);
        let original, open_head = read_head session_dir in
        let write contents =
          match Fs_compat.save_file_atomic (canonical_path session_dir) contents with
          | Ok () -> ()
          | Error detail -> fail detail
        in
        Fun.protect ~finally:(fun () -> write original) (fun () ->
          write "{";
          check bool "head unreadable" false (allowed ~turn:1));
        (* Closing this turn preserves its content. The same chain, however,
           must not vouch for a different bundle of the same length. *)
        let bundle (head : Objects.head) =
          match head.history.turns with
          | [ turn ] -> (turn.bundle :> string)
          | _ -> fail "expected one closed turn"
        in
        save_other ~session_dir ~turn_count:1 (round @ [ tool_result ]);
        let closed, closed_head = read_head session_dir in
        check bool "closing changed the head bytes" true (not (String.equal original closed));
        check bool "the same content repacked into a bundle" true (allowed ~turn:1);
        save_other ~session_dir ~turn_count:1 [ message User "another request"; call; tool_result ];
        let other = bundle (snd (read_head session_dir)) in
        let changed = Str.replace_first (Str.regexp_string (bundle closed_head)) other closed in
        Fun.protect ~finally:(fun () -> write closed) (fun () ->
          check bool "only the bundle reference changed" true (not (String.equal changed closed));
          write changed;
          let _, head = read_head session_dir in
          check string "the unchecked content digest still matches"
            (Agent_core_sha256.to_hex (Objects.head_content_digest open_head))
            (Agent_core_sha256.to_hex (Objects.head_content_digest head));
          check bool "a substituted bundle refuses retry" false (allowed ~turn:1));
        save_other ~session_dir ~turn_count:2 (round @ turn_messages "another writer");
        check bool "head advanced" false (allowed ~turn:1)))

let () =
  run "keeper checkpoint tail save"
    [ ( "model retry"
      , [ test_case "needs the current persisted tool boundary" `Quick
            test_model_retry_checks_canonical_tool_boundary ] )
    ; ( "naming a tail"
      , [ test_case "a tail's reference names the whole history from its own proof" `Quick
            test_a_tail_reference_names_the_whole_history_from_its_own_proof
        ; test_case "a tail retained or persisted holds the whole history" `Quick
            test_a_tail_retained_or_persisted_holds_the_whole_history
        ; test_case "a tail off its read or its base is refused" `Quick
            test_a_tail_off_its_read_or_its_base_is_refused
        ; test_case "a tail saved as its recovery copy is named by its save" `Quick
            test_a_tail_saved_as_its_recovery_copy_is_named_by_its_save ] )
    ; ( "continuing a retained head"
      , [ test_case "a turn continues a retained head by its chain" `Quick
            test_a_turn_continues_a_retained_head_by_its_chain
        ; test_case "a canonical read continues a retained head" `Quick
            test_a_canonical_read_continues_a_retained_head ] )
    ; ( "saving a tail"
      , [ test_case "a tail saved onto its head keeps the messages before it" `Quick
            test_a_tail_saved_onto_its_head_keeps_the_messages_before_it
        ; test_case "a tail saved after another writer keeps the messages before its base" `Quick
            test_a_tail_saved_after_another_writer_keeps_the_messages_before_its_base
        ; test_case "a tail saved without a proof keeps the messages before its base" `Quick
            test_a_tail_saved_without_a_proof_keeps_the_messages_before_its_base
        ] )
    ; ( "refusing a tail"
      , [ test_case "a tail whose base is gone from the head is refused" `Quick
            test_a_tail_whose_base_is_gone_from_the_head_is_refused
        ; test_case "a tail without a stored head is saved only from message 0" `Quick
            test_a_tail_without_a_stored_head_is_saved_only_from_message_0
        ; test_case "a tail is not planned onto a proof of another base" `Quick
            test_a_tail_is_not_planned_onto_a_proof_of_another_base
        ; test_case "a missing head turn bundle before the base refuses the save" `Quick
            (missing_bundle_before_the_base ~turn_count:5 ~from:6 ~counted:false)
        ; test_case "a missing bundle under a counted head refuses the save" `Quick
            (missing_bundle_before_the_base ~turn_count:5 ~from:6 ~counted:true)
        ; test_case "a missing segment bundle before the base refuses the save" `Quick
            (missing_bundle_before_the_base ~turn_count:70 ~from:136 ~counted:true)
        ; test_case "a tail over an unreadable segment is refused" `Quick
            test_a_tail_over_an_unreadable_segment_is_refused
        ; test_case "an unencodable tail is saved as its recovery copy" `Quick
            test_an_unencodable_tail_is_saved_as_its_recovery_copy
        ; test_case "the saved history keeps the command it ran" `Quick
            test_the_saved_history_keeps_the_command_it_ran
        ] )
    ]
