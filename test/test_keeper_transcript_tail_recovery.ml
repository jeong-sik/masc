(** Boot-time transcript tail recovery over persisted keepers. *)

open Alcotest
open Masc

module Recovery = Keeper_transcript_tail_recovery

let make_meta name =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
  | Ok meta -> meta
  | Error detail -> failf "keeper meta fixture failed: %s" detail
;;

let with_workspace f =
  let root = Filename.temp_file "transcript-tail-" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config root in
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Fs_compat.remove_tree root)
    (fun () -> f config)
;;

let checkpoint ~trace_id ~name ~turn_count messages : Agent_core.Checkpoint.t =
  { provider_binding = None; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id = trace_id
  ; agent_name = name
  ; model = "fixture-model"
  ; system_prompt = None
  ; messages
  ; usage = Agent_core.Types.empty_usage
  ; turn_count
  ; created_at = 1.0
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
;;

let text role value = Agent_core.Types.make_message ~role [ Agent_core.Types.Text value ]

let request id =
  Agent_core.Types.make_message
    ~role:Agent_core.Types.Assistant
    [ Agent_core.Types.ToolUse { id; name = "read_file"; input = `Assoc [] } ]
;;

let answer id =
  Agent_core.Types.make_message
    ~role:Agent_core.Types.Tool
    [ Agent_core.Types.ToolResult
        { tool_use_id = id
        ; content = "read"
        ; outcome = Agent_core.Types.Tool_succeeded
        ; json = None
        ; content_blocks = None
        }
    ]
;;

(* A persisted keeper with an empty session directory: its trace id and the
   directory. *)
let persisted_keeper config name =
  let meta = make_meta name in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let trace_id = Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id in
  let session_dir = Filename.concat (Keeper_fs.session_base_dir config) trace_id in
  Unix.mkdir session_dir 0o700;
  trace_id, session_dir
;;

let save ~session_dir ~boundary checkpoint =
  match
    Keeper_checkpoint_store.save_agent_core_classified
      ~session_dir
      ~history_retained:0
      ~boundary
      checkpoint
  with
  | Ok (Keeper_checkpoint_store.Saved _) -> ()
  | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail "the fixture save was stale"
  | Error detail -> failf "fixture save: %s" detail
;;

let canonical_bytes ~session_dir ~trace_id =
  In_channel.with_open_bin
    (Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:trace_id)
    In_channel.input_all
;;

let head_of_canonical ~session_dir ~trace_id : Agent_core.Checkpoint_objects.head =
  match
    Agent_core.Checkpoint_objects.head_of_string (canonical_bytes ~session_dir ~trace_id)
  with
  | Ok head -> head
  | Error error -> fail (Agent_core.Checkpoint_objects.load_error_to_string error)
;;

(* Removes one object the head names, so the history can no longer be read
   whole. *)
let remove_object ~session_dir ~trace_id named =
  Sys.remove
    (Keeper_checkpoint_object_store.path
       ~session_dir
       (named (head_of_canonical ~session_dir ~trace_id)));
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id with
  | Error (_ : Keeper_checkpoint_store.checkpoint_load_error) -> ()
  | Ok _ -> fail "the fixture still loads whole"
;;

(* The bundle of the first closed turn: a reading that ends in a later turn
   does not read it. *)
let first_turn_bundle (head : Agent_core.Checkpoint_objects.head) =
  match head.history.turns with
  | [] -> fail "the fixture has no closed turn"
  | (first : Agent_core.Checkpoint_objects.turn) :: _ -> first.bundle
;;

(* The object that holds the tool list: a whole load reads it, a reading of
   the messages does not. *)
let tools_object (head : Agent_core.Checkpoint_objects.head) = head.header_objects.tools

let recover ?(operation_was_cut_off = fun (_ : string) -> Ok false) config =
  Recovery.recover_open_tails ~operation_was_cut_off config
;;

let only_outcome (report : Recovery.report) =
  match report.outcomes with
  | [ ((_ : string), outcome) ] -> outcome
  | outcomes -> failf "unexpected outcomes: %d" (List.length outcomes)
;;

(* A turn that called a tool and got its result. *)
let closed_turn =
  [ text Agent_core.Types.User "q1"
  ; request "call-done"
  ; answer "call-done"
  ; text Agent_core.Types.Assistant "a1"
  ]
;;

(* A persisted keeper whose trace has no canonical checkpoint -- an
   official-client lane, or a trace whose checkpoint a purge moved aside --
   has no open tool cycle to close. The session directory exists, as it does
   for such a keeper on a live workspace, and holds no checkpoint. *)
let test_a_keeper_without_a_canonical_checkpoint_has_nothing_to_recover () =
  with_workspace @@ fun config ->
  let name = "no-checkpoint" in
  let meta = make_meta name in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let session_dir =
    Filename.concat
      (Keeper_fs.session_base_dir config)
      (Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id)
  in
  Unix.mkdir session_dir 0o700;
  let report = recover config in
  check int "one keeper examined" 1 report.Recovery.examined;
  check int "no recovery failure" 0 report.Recovery.failed;
  match report.Recovery.outcomes with
  | [ (reported, Recovery.Nothing_to_close) ] ->
    check string "the keeper is reported" name reported
  | [ (_, Recovery.Checkpoint_unavailable _) ] ->
    fail "a missing checkpoint is not a load failure"
  | outcomes -> failf "unexpected outcomes: %d" (List.length outcomes)
;;

(* Each keeper the recovery examines tells the startup watchdog that the boot
   is moving, so a long history is slow, not stuck. *)
let test_each_keeper_reports_startup_progress () =
  with_workspace @@ fun config ->
  let meta = make_meta "reports-progress" in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let session_dir =
    Filename.concat
      (Keeper_fs.session_base_dir config)
      (Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id)
  in
  Unix.mkdir session_dir 0o700;
  Startup_progress.reset ();
  Unix.sleepf 0.5;
  let silent = Startup_progress.idle_seconds () in
  let report = recover config in
  check int "one keeper examined" 1 report.Recovery.examined;
  check bool "the examination ended the silence" true
    (Startup_progress.idle_seconds () < silent)
;;

(* A canonical the build before the last [checkpoint_version] bump wrote, whose
   history ends in a tool call with no result. The next turn starts fresh and
   does not replay it, so there is nothing to close: every boot leaves the
   file as it is and counts no failure. *)
let test_a_superseded_checkpoint_has_nothing_to_recover () =
  with_workspace @@ fun config ->
  let name = "superseded-checkpoint" in
  let meta = make_meta name in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let trace_id = Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id in
  let session_dir = Filename.concat (Keeper_fs.session_base_dir config) trace_id in
  Unix.mkdir session_dir 0o700;
  let checkpoint =
    checkpoint ~trace_id ~name ~turn_count:1 [ text Agent_core.Types.User "q"; request "call-open" ]
  in
  let earlier =
    match Agent_core.Checkpoint.to_json checkpoint with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if String.equal key "version"
              then key, `Int (Agent_core.Checkpoint.checkpoint_version - 1)
              else key, value)
           fields)
    | _ -> fail "a checkpoint document is a JSON object"
  in
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:trace_id in
  let bytes = Yojson.Safe.to_string earlier in
  (match Fs_compat.save_file_atomic path bytes with
   | Ok () -> ()
   | Error detail -> failf "superseded fixture: %s" detail);
  (match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id with
   | Error (Keeper_checkpoint_store.Superseded_version _) -> ()
   | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
   | Ok _ -> fail "the superseded fixture still loads");
  let boot label =
    let report = recover config in
    check int (label ^ ": no recovery failure") 0 report.Recovery.failed;
    check int (label ^ ": nothing closed") 0 report.Recovery.closed;
    match report.Recovery.outcomes with
    | [ (_, Recovery.Nothing_to_close) ] -> ()
    | [ (_, Recovery.Checkpoint_unavailable error) ] ->
      failf "%s: %s" label (Keeper_checkpoint_store.saved_history_ref_error_to_string error)
    | outcomes -> failf "%s: unexpected outcomes: %d" label (List.length outcomes)
  in
  boot "first boot";
  boot "next boot";
  check string "the superseded file is left in place" bytes
    (In_channel.with_open_bin path In_channel.input_all)
;;

(* A history that ends with a request without a result. The boot appends
   one, and the next boot finds nothing to do. [boundary] is how that history
   was saved and [open_messages] how many messages the save leaves open in
   the head, which says where the reading meets the request. *)
let check_a_request_that_awaits_results_is_closed ~boundary ~open_messages =
  with_workspace @@ fun config ->
  let name = "open-tail" in
  let trace_id, session_dir = persisted_keeper config name in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:1 closed_turn);
  let interrupted = closed_turn @ [ text Agent_core.Types.User "q2"; request "call-open" ] in
  save ~session_dir ~boundary (checkpoint ~trace_id ~name ~turn_count:2 interrupted);
  let head = head_of_canonical ~session_dir ~trace_id in
  check int "the messages the head leaves open" open_messages
    (List.length head.history.open_messages);
  let report = recover config in
  check int "one keeper closed" 1 report.Recovery.closed;
  check int "one result appended" 1 report.Recovery.tool_results_appended;
  check int "no recovery failure" 0 report.Recovery.failed;
  (match only_outcome report with
   | Recovery.Closed { tool_use_ids; result_errors; turn } ->
     check (list string) "an unlinked call needs no journal" [] result_errors;
     check (list string) "the request without a result" [ "call-open" ] tool_use_ids;
     check bool "the turn ended with its process" true (turn = Recovery.Turn_ended)
   | Recovery.Nothing_to_close -> fail "the open request was left as it was"
   | Recovery.Unparseable _ | Recovery.Meta_unavailable _ | Recovery.Checkpoint_unavailable _
   | Recovery.Commit_rejected _ -> fail "the open request was not closed");
  (match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id with
   | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
   | Ok stored ->
     check int "one message appended" (List.length interrupted + 1) (List.length stored.messages);
     (match Keeper_transcript_unit.validate_provider_transcript stored.messages with
      | Ok () -> ()
      | Error error ->
        fail (Keeper_transcript_unit.show_provider_transcript_error error)));
  let after_first_boot = canonical_bytes ~session_dir ~trace_id in
  let next = recover config in
  check int "the next boot closes nothing" 0 next.Recovery.closed;
  (match only_outcome next with
   | Recovery.Nothing_to_close -> ()
   | Recovery.Closed _ | Recovery.Unparseable _ | Recovery.Meta_unavailable _
   | Recovery.Checkpoint_unavailable _ | Recovery.Commit_rejected _ ->
     fail "the next boot did not find the history closed");
  check string "the next boot writes nothing" after_first_boot
    (canonical_bytes ~session_dir ~trace_id)
;;

(* The turn a process death interrupted: the request is the head's last open
   message. *)
let test_a_request_that_awaits_results_in_the_open_turn_is_closed () =
  check_a_request_that_awaits_results_is_closed
    ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    ~open_messages:2
;;

(* A checkpoint purge saves the history it rewrote as closed turns and keeps
   a request that awaits results at its end: the head leaves no message open
   and the request is the last message of the last bundle. *)
let test_a_request_that_awaits_results_at_the_end_of_a_closed_turn_is_closed () =
  check_a_request_that_awaits_results_is_closed
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    ~open_messages:0
;;

let check_left_as_it_is label config ~session_dir ~trace_id =
  let before = canonical_bytes ~session_dir ~trace_id in
  let report =
    recover config ~operation_was_cut_off:(fun (_ : string) ->
      failf "%s: no request awaits results, so there is nothing to ask" label)
  in
  check int (label ^ ": nothing closed") 0 report.Recovery.closed;
  check int (label ^ ": no recovery failure") 0 report.Recovery.failed;
  check int (label ^ ": nothing unparseable") 0 report.Recovery.unparseable;
  (match only_outcome report with
   | Recovery.Nothing_to_close -> ()
   | Recovery.Checkpoint_unavailable error ->
     failf "%s: %s" label (Keeper_checkpoint_store.saved_history_ref_error_to_string error)
   | Recovery.Closed _ | Recovery.Unparseable _ | Recovery.Meta_unavailable _
   | Recovery.Commit_rejected _ -> failf "%s: the history was not left as it is" label);
  check string (label ^ ": the canonical is as it was") before
    (canonical_bytes ~session_dir ~trace_id)
;;

(* A closed turn, then a turn cut at a request that awaits its results. *)
let persisted_keeper_cut_at_a_request config name =
  let trace_id, session_dir = persisted_keeper config name in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:1 closed_turn);
  let interrupted = closed_turn @ [ text Agent_core.Types.User "q2"; request "call-open" ] in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    (checkpoint ~trace_id ~name ~turn_count:2 interrupted);
  trace_id, session_dir, interrupted
;;

let open_messages ~session_dir ~trace_id =
  List.length (head_of_canonical ~session_dir ~trace_id).history.open_messages
;;

(* The cut turn ran a chat operation, which goes on from this history. Its
   messages stay open with the result appended to them, so the turn that goes
   on has them in its request. The call may still turn out to have a result of
   its own: that history then replaces this one and the turn closed before the
   operation is not written again. *)
let test_the_turn_of_a_chat_operation_is_left_open () =
  with_workspace @@ fun config ->
  let name = "cut-in-a-chat" in
  let trace_id, session_dir, interrupted = persisted_keeper_cut_at_a_request config name in
  let first_turn () =
    Keeper_checkpoint_object_store.path
      ~session_dir
      (first_turn_bundle (head_of_canonical ~session_dir ~trace_id))
  in
  let first_turn_before = first_turn () in
  let report = recover config ~operation_was_cut_off:(fun (_ : string) -> Ok true) in
  check int "one keeper closed" 1 report.Recovery.closed;
  check int "no recovery failure" 0 report.Recovery.failed;
  (match only_outcome report with
   | Recovery.Closed { tool_use_ids; result_errors = []; turn = Recovery.Turn_left_open } ->
     check (list string) "the request without a result" [ "call-open" ] tool_use_ids
   | Recovery.Closed _ | Recovery.Nothing_to_close | Recovery.Unparseable _
   | Recovery.Meta_unavailable _ | Recovery.Checkpoint_unavailable _
   | Recovery.Commit_rejected _ -> fail "the chat operation's turn was not left open");
  check int "the question, the request and its result are open" 3
    (open_messages ~session_dir ~trace_id);
  check_left_as_it_is "the next boot" config ~session_dir ~trace_id;
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:3
       (interrupted @ [ answer "call-open"; text Agent_core.Types.Assistant "a2" ]));
  check int "the answer closes the operation's messages" 0 (open_messages ~session_dir ~trace_id);
  check string "the turn before them is the object it was" first_turn_before (first_turn ())
;;

(* Whether the cut turn ran a chat operation is not known. The request gets its
   result all the same. The turn is left open, since a closed message does not
   open again, and the boot counts the failure. *)
let test_a_turn_is_left_open_when_its_operation_cannot_be_read () =
  with_workspace @@ fun config ->
  let trace_id, session_dir, (_ : Agent_core.Types.message list) =
    persisted_keeper_cut_at_a_request config "operation-unread"
  in
  let report = recover config ~operation_was_cut_off:(fun (_ : string) -> Error "no owner") in
  check int "one keeper closed" 1 report.Recovery.closed;
  check int "one result appended" 1 report.Recovery.tool_results_appended;
  check int "one recovery failure" 1 report.Recovery.failed;
  (match only_outcome report with
   | Recovery.Closed { turn = Recovery.Operation_unread detail; _ } ->
     check string "why it is not known" "no owner" detail
   | Recovery.Closed { turn = Recovery.Turn_ended | Recovery.Turn_left_open; _ }
   | Recovery.Nothing_to_close | Recovery.Unparseable _ | Recovery.Meta_unavailable _
   | Recovery.Checkpoint_unavailable _ | Recovery.Commit_rejected _ ->
     fail "the unread operation was not reported");
  check int "the question, the request and its result are open" 3
    (open_messages ~session_dir ~trace_id)
;;

let test_a_history_whose_requests_are_answered_is_left_as_it_is () =
  with_workspace @@ fun config ->
  let name = "answered" in
  let trace_id, session_dir = persisted_keeper config name in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:1 closed_turn);
  check_left_as_it_is "a closed turn" config ~session_dir ~trace_id;
  (* The open turn of a keeper that was answering, not calling. *)
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    (checkpoint ~trace_id ~name ~turn_count:2 (closed_turn @ [ text Agent_core.Types.User "q2" ]));
  check_left_as_it_is "an open turn without a request" config ~session_dir ~trace_id
;;

(* No message requests a tool call. Every message is read and the history is
   still not loaded whole: the object that holds its tool list is gone and the
   boot still answers. *)
let test_a_history_without_a_request_is_left_as_it_is () =
  with_workspace @@ fun config ->
  let name = "no-request" in
  let trace_id, session_dir = persisted_keeper config name in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:1
       [ text Agent_core.Types.User "q"; text Agent_core.Types.Assistant "a" ]);
  remove_object ~session_dir ~trace_id tools_object;
  check_left_as_it_is "no message requests" config ~session_dir ~trace_id
;;

(* The last request has its results in the last turn, so the turn before it is
   not read: its bundle is gone and the boot still answers. *)
let test_an_answered_end_is_told_without_the_turns_before_it () =
  with_workspace @@ fun config ->
  let name = "answered-end" in
  let trace_id, session_dir = persisted_keeper config name in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:1 closed_turn);
  let second_turn =
    [ text Agent_core.Types.User "q2"
    ; request "call-second"
    ; answer "call-second"
    ; text Agent_core.Types.Assistant "a2"
    ]
  in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:2 (closed_turn @ second_turn));
  remove_object ~session_dir ~trace_id first_turn_bundle;
  check_left_as_it_is "the last turn alone" config ~session_dir ~trace_id
;;

(* A request that awaits results sends the boot to the whole history, which
   cannot be read: nothing is appended to a history it has not read. *)
let test_an_unanswered_end_is_decided_by_the_whole_history () =
  with_workspace @@ fun config ->
  let name = "unanswered-end" in
  let trace_id, session_dir = persisted_keeper config name in
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    (checkpoint ~trace_id ~name ~turn_count:1 closed_turn);
  save
    ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    (checkpoint ~trace_id ~name ~turn_count:2
       (closed_turn @ [ text Agent_core.Types.User "q2"; request "call-open" ]));
  remove_object ~session_dir ~trace_id first_turn_bundle;
  let before = canonical_bytes ~session_dir ~trace_id in
  let report = recover config in
  check int "nothing closed" 0 report.Recovery.closed;
  check int "one recovery failure" 1 report.Recovery.failed;
  (match only_outcome report with
   | Recovery.Checkpoint_unavailable (_ : Keeper_checkpoint_store.Saved_history.ref_error) -> ()
   | Recovery.Nothing_to_close -> fail "the open request was not seen"
   | Recovery.Closed _ -> fail "a result was appended to a history that was not read"
   | Recovery.Unparseable _ | Recovery.Meta_unavailable _ | Recovery.Commit_rejected _ ->
     fail "the unreadable history was reported as something else");
  check string "the canonical is as it was" before (canonical_bytes ~session_dir ~trace_id)
;;

let () =
  run
    "keeper_transcript_tail_recovery"
    [ ( "recover_open_tails"
      , [ test_case
            "a keeper without a canonical checkpoint has nothing to recover"
            `Quick
            test_a_keeper_without_a_canonical_checkpoint_has_nothing_to_recover
        ; test_case
            "each keeper reports startup progress"
            `Quick
            test_each_keeper_reports_startup_progress
        ; test_case
            "a superseded checkpoint has nothing to recover"
            `Quick
            test_a_superseded_checkpoint_has_nothing_to_recover
        ; test_case
            "a request that awaits results in the open turn is closed"
            `Quick
            test_a_request_that_awaits_results_in_the_open_turn_is_closed
        ; test_case
            "a request that awaits results at the end of a closed turn is closed"
            `Quick
            test_a_request_that_awaits_results_at_the_end_of_a_closed_turn_is_closed
        ; test_case
            "the turn of a chat operation is left open"
            `Quick
            test_the_turn_of_a_chat_operation_is_left_open
        ; test_case
            "a turn is left open when its operation cannot be read"
            `Quick
            test_a_turn_is_left_open_when_its_operation_cannot_be_read
        ] )
    ; ( "a history read from its end"
      , [ test_case
            "a history whose requests are answered is left as it is"
            `Quick
            test_a_history_whose_requests_are_answered_is_left_as_it_is
        ; test_case
            "a history without a request is left as it is"
            `Quick
            test_a_history_without_a_request_is_left_as_it_is
        ; test_case
            "an answered end is told without the turns before it"
            `Quick
            test_an_answered_end_is_told_without_the_turns_before_it
        ; test_case
            "an unanswered end is decided by the whole history"
            `Quick
            test_an_unanswered_end_is_decided_by_the_whole_history
        ] )
    ]
;;
