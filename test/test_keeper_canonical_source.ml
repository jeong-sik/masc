(** A framed client's vendor session is resumed only while the Keeper's
    canonical source is the one the session settled against. The same stored
    history gives the same source however the turn read it, and another
    history, System or added message gives another one. *)

open Alcotest
open Masc
module History = Keeper_turn_history
module Objects = Agent_core.Checkpoint_objects
module Source = Keeper_canonical_source
module Store = Keeper_checkpoint_store

let () = Server_startup_state.mark_state_ready () |> Result.get_ok

let keeper_name = "canonical-source-keeper"
let session_id = "session"

let message ?origin ?(metadata = []) role text =
  Agent_core.Types.make_message ?origin ~metadata ~role [ Agent_core.Types.Text text ]

let user = message Agent_core.Types.User
let turn label = [ user (label ^ " asks"); message Agent_core.Types.Assistant (label ^ " answers") ]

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

(* Turns saved one by one, so the head holds a closed turn for each. *)
let save_turns ~session_dir labels =
  let save_first turn_count =
    let messages = List.concat_map turn (List.take turn_count labels) in
    match
      Store.save_agent_core_classified ~session_dir
        ~history_retained:File_setting.(read checkpoint_history_retained)
        ~boundary:Objects.Turn_closes
        (checkpoint ~turn_count messages)
    with
    | Ok (Store.Saved _) -> ()
    | Ok (Store.Stale_noop _) -> failf "the save of turn %d was stale" turn_count
    | Error detail -> failf "the save of turn %d: %s" turn_count detail
  in
  List.iteri (fun index (_ : string) -> save_first (index + 1)) labels

let four_turns = [ "one"; "two"; "three"; "four" ]

let with_session labels f =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let root = Filename.temp_dir "keeper-canonical-source" "" in
    let session_dir = Filename.concat root session_id in
    Unix.mkdir session_dir 0o700;
    let rec remove path =
      match Unix.lstat path with
      | { Unix.st_kind = Unix.S_DIR; _ } ->
        Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      | (_ : Unix.stats) -> Unix.unlink path
    in
    Fun.protect ~finally:(fun () -> remove root) (fun () ->
      save_turns ~session_dir labels;
      f session_dir))

let loaded label = function
  | Ok value -> value
  | Error error -> failf "%s: %s" label (Store.checkpoint_load_error_to_string error)

let whole ~session_dir =
  History.Full
    (Store.load_agent_core_for_save ~keeper_name ~session_dir ~session_id |> loaded "the whole history")

let tail ~session_dir ~from =
  History.Tail
    (Store.load_agent_core_tail_for_save ~keeper_name ~session_dir ~session_id ~from
     |> loaded (Printf.sprintf "the tail from message %d" from))

(* [history] with messages the turn holds after the stored ones. *)
let holding history after =
  let checkpoint = History.checkpoint history in
  History.with_checkpoint history
    { checkpoint with Agent_core.Checkpoint.messages = checkpoint.messages @ after }

let guard =
  { Keeper_official_client_host.guard_system_prompt = "You keep the lane."
  ; guard_rest = []
  ; resume_system_notice = None
  }

(* The source of a turn that holds [history], hands its client [view] of its
   messages and whose hooks added [nudges]. *)
let source ?(system_guard = guard) ?(view = Fun.id) ?(nudges = []) ~session_dir history =
  Source.of_turn ~history_front:(History.front ~session_dir history) ~system_guard
    ~initial_messages:(view (History.checkpoint history).messages) ~nudges

let same label (expected : Source.t) (actual : Source.t) =
  check string label (Agent_core_sha256.to_hex expected.sha256)
    (Agent_core_sha256.to_hex actual.sha256);
  check int (label ^ ", by count") expected.message_count actual.message_count

let another label (known : Source.t) (actual : Source.t) =
  check bool label false (Agent_core_sha256.equal known.sha256 actual.sha256)

let test_the_same_history_is_the_same_source () =
  with_session four_turns (fun session_dir ->
    let read_whole = source ~session_dir (whole ~session_dir) in
    check int "every stored message is covered" 8 read_whole.message_count;
    same "another whole read" read_whole (source ~session_dir (whole ~session_dir));
    List.iter
      (fun from ->
         let history = tail ~session_dir ~from in
         check bool (Printf.sprintf "the tail from message %d leaves some out" from) true
           (History.first_message history > 0);
         same (Printf.sprintf "a tail from message %d" from) read_whole (source ~session_dir history))
      [ 2; 4; 6 ];
    (* What a client is handed when it takes no images, or when a turn closes
       a call an earlier one left open. *)
    same "a view with other content" read_whole
      (source ~session_dir ~view:(List.map (fun (_ : Agent_core.Types.message) -> user "[image]"))
         (whole ~session_dir));
    same "a longer view" read_whole
      (source ~session_dir ~view:(fun messages -> user "closed" :: messages) (whole ~session_dir)))

let test_another_history_or_system_is_another_source () =
  let known =
    with_session four_turns (fun session_dir ->
      let history = whole ~session_dir in
      let known = source ~session_dir history in
      another "another System" known
        (source ~session_dir ~system_guard:{ guard with guard_system_prompt = "You lead the lane." } history);
      another "another scope of the System" known
        (source ~session_dir ~system_guard:{ guard with guard_rest = [ "scope", `String "base" ] } history);
      known)
  in
  List.iter
    (fun (label, labels) ->
       with_session labels (fun session_dir ->
         another label known (source ~session_dir (whole ~session_dir));
         another (label ^ ", by a tail") known (source ~session_dir (tail ~session_dir ~from:4))))
    [ "one more stored turn", four_turns @ [ "five" ]
    ; "one stored turn less", List.take 3 four_turns
    ; "another first turn", "zero" :: List.drop 1 four_turns
    ]

let bridged =
  message Agent_core.Types.User "a turn the vendor session answered"
    ~metadata:
      [ ( Keeper_turn_bridge.bridged_turn_ref_metadata_key
        , `String (Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:5)) )
      ]

let test_what_comes_after_the_stored_history () =
  with_session four_turns (fun session_dir ->
    let history = whole ~session_dir in
    let known = source ~session_dir history in
    same "a bridged turn" known (source ~session_dir (holding history [ bridged ]));
    let hydrated text = holding history [ bridged; user text ] in
    let one_more = source ~session_dir (hydrated "a turn the checkpoint lacks") in
    another "a turn the checkpoint lacks" known one_more;
    check int "that turn is covered" 9 one_more.message_count;
    another "another turn in its place" one_more
      (source ~session_dir (hydrated "another turn the checkpoint lacks"));
    let nudged = source ~session_dir ~nudges:[ user "look again" ] in
    let nudge = nudged history in
    another "a nudge" known nudge;
    check int "the nudge is covered" 9 nudge.message_count;
    another "another nudge" nudge (source ~session_dir ~nudges:[ user "stop" ] history);
    same "the same nudge after a bridged turn" nudge (nudged (holding history [ bridged ]));
    (* The tail comes last: its read replaces the proof [history] was read
       with, and a list no read proved is another source whatever it holds. *)
    same "the same nudge after a tail" nudge (nudged (tail ~session_dir ~from:4)))

(* A continuation installs the checkpoint its turn goes on from. The turn
   after it loads that checkpoint, and must not read it as another source. *)
let test_an_installed_checkpoint_is_the_history_the_next_turn_loads () =
  with_session four_turns (fun session_dir ->
    let stored, expected_source_ref =
      match Store.load_agent_core_with_ref ~session_dir ~session_id with
      | Ok loaded -> loaded
      | Error error -> failf "the stored checkpoint: %s" (Store.checkpoint_ref_load_error_to_string error)
    in
    let admitted =
      { stored with Agent_core.Checkpoint.messages = stored.messages @ [ user "the approval settled" ] }
    in
    (match
       Store.save_agent_core_if_source ~keeper_name ~session_dir ~expected_source_ref
         ~boundary:Objects.Turn_continues admitted
       |> Store.require_confirmed_installation
     with
     | Ok (_ : Keeper_checkpoint_ref.t) -> ()
     | Error (_ : Store.checkpoint_installation) -> fail "the admitted checkpoint was not installed");
    let continued = source ~session_dir (History.Full admitted) in
    check int "the admitted message is stored" 9 continued.message_count;
    same "the next turn's load" continued (source ~session_dir (whole ~session_dir)))

let test_a_list_no_read_proved_is_covered_message_by_message () =
  with_session four_turns (fun session_dir ->
    let history = whole ~session_dir in
    let apart initial_messages =
      Source.of_turn ~history_front:History.starts_whole ~system_guard:guard ~initial_messages ~nudges:[]
    in
    let messages = (History.checkpoint history).messages in
    let every_message = apart messages in
    check int "every message is covered" 8 every_message.message_count;
    same "the same messages as other values" every_message (apart (List.concat_map turn four_turns));
    another "one message less" every_message (apart (List.drop 1 messages));
    let carried = message ~origin:Agent_core.Types.System_context Agent_core.Types.System "the time" in
    same "carried context and a bridged turn" every_message (apart (messages @ [ bridged; carried ]));
    Store.forget_turn_proofs ~session_root:(Filename.dirname session_dir) ~keeper_name;
    same "a history whose proof is gone" every_message (source ~session_dir history))

let () =
  run "keeper canonical source"
    [ ( "source"
      , [ test_case "the same history is the same source" `Quick test_the_same_history_is_the_same_source
        ; test_case "another history or System is another source" `Quick
            test_another_history_or_system_is_another_source
        ; test_case "what comes after the stored history" `Quick test_what_comes_after_the_stored_history
        ; test_case "an installed checkpoint is the history the next turn loads" `Quick
            test_an_installed_checkpoint_is_the_history_the_next_turn_loads
        ; test_case "a list no read proved is covered message by message" `Quick
            test_a_list_no_read_proved_is_covered_message_by_message
        ] )
    ]
