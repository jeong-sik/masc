open Alcotest
open Masc
open Test_keeper_connector_attention_batch_fixture

module Q = Keeper_event_queue
module A = Keeper_external_attention

let test_unread_connector_sources_survive_other_completed_work ~failure () =
  List.iter (fun count ->
    with_ctx (Printf.sprintf "connector-unread-%d" count)
      (fun ~base_path ~keeper_name ~meta ~ctx ->
        let messages = List.init count (fun index ->
          connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"restore-channel"
            ~message_id:(string_of_int index) ~arrived_at:(Float.of_int (index + 1))
            ~content:(Printf.sprintf "original message %d" index)) in
        List.iter (enqueue_exn ~base_path keeper_name) messages;
        let path = A.attention_path ~base_path ~keeper_name in
        let original = Fs_compat.load_file path in
        let backup = path ^ ".fixture-backup" in
        (match failure with
         | `Torn_tail -> Fs_compat.save_file path (original ^ "{")
         | `Unreadable -> Sys.rename path backup; Unix.mkdir path 0o700
         | `Missing_file -> Sys.rename path backup
         | `Missing_rows -> Fs_compat.save_file path "");
        let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
          ~ctx ~meta_after_triage:meta in
        let assert_read_failure intake =
          match intake.Keeper_heartbeat_stimulus_intake.event_queue_intake_error with
          | Some (Keeper_heartbeat_stimulus_intake.Connector_read_failed error)
            when failure = `Torn_tail || failure = `Unreadable ->
            check bool "connector read failure is a retry, not a crashed cycle" false
              (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_counts_as_cycle_failure
                 (Keeper_heartbeat_stimulus_intake.Connector_read_failed error))
          | Some (Keeper_heartbeat_stimulus_intake.Connector_item_missing _)
            when failure = `Missing_file || failure = `Missing_rows -> ()
          | _ -> fail "unread connector store was treated as missing content" in
        let first = intake () in
        assert_read_failure first;
        check int "unread connector sources are not admitted" 0
          (Keeper_heartbeat_source_batch.count first.source_batch);
        check bool "unread connector sources add no scheduling trigger" true
          (first.event_queue_triggers = []);
        check bool "independently scheduled work survives unread connector content" true
          (Keeper_heartbeat_loop.should_run_turn_after_event_intake
             ~scheduled:true
             ~event_queue_intake_error:first.event_queue_intake_error);
        check bool "unread content does not create an unscheduled turn" false
          (Keeper_heartbeat_loop.should_run_turn_after_event_intake
             ~scheduled:false
             ~event_queue_intake_error:first.event_queue_intake_error);
        let bootstrap : Q.stimulus =
          { post_id = "readable-other-work"; urgency = Q.Low; arrived_at = 10.; payload = Q.Bootstrap } in
        enqueue_exn ~base_path keeper_name bootstrap;
        let mixed = intake () in
        assert_read_failure mixed;
        check (list string) "only readable work enters the completed turn"
          [ bootstrap.post_id ]
          (Keeper_heartbeat_source_batch.stimuli mixed.source_batch
           |> List.map (fun (source : Q.stimulus) -> source.post_id));
        check bool "unrelated admitted work can still run" true
          (Keeper_heartbeat_loop.should_run_turn_after_event_intake
             ~scheduled:true
             ~event_queue_intake_error:mixed.event_queue_intake_error);
        let complete batch =
          match Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
            (Some (completed_outcome meta)) with
          | Keeper_heartbeat_loop.Batch_ack_completed ->
            List.iter (fun selection ->
              match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
                ~base_path keeper_name ~applied_at:1000. ~selection with
              | Ok (Keeper_registry_event_queue.Turn_source_acked
                  (Keeper_registry_event_queue.Acked _ | Keeper_registry_event_queue.Already_acked _)) -> ()
              | Ok _ -> fail "completion did not settle the admitted source"
              | Error detail -> fail detail)
              (Keeper_heartbeat_source_batch.selections batch)
          | _ -> fail "completed turn did not use normal batch settlement" in
        complete mixed.source_batch;
        let pending_ids () =
          match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
          | Error detail -> fail detail
          | Ok queue -> Q.to_list queue |> List.map (fun (source : Q.stimulus) -> source.post_id) in
        check (list string) "successful other work cannot ACK unread messages"
          (List.map (fun (source : Q.stimulus) -> source.post_id) messages) (pending_ids ());
        (match failure with
         | `Torn_tail | `Missing_rows -> Fs_compat.save_file path original
         | `Unreadable -> Unix.rmdir path; Sys.rename backup path
         | `Missing_file -> Sys.rename backup path);
        let restored = intake () in
        check int "restored original messages enter the next turn" count
          (Keeper_heartbeat_source_batch.count restored.source_batch);
        check (list string) "restoration delivers every original body"
          (List.init count (Printf.sprintf "original message %d"))
          (List.map (fun (event : Keeper_world_observation.pending_board_event) -> (Option.get event.preview))
             restored.pending_board_events);
        complete restored.source_batch;
        check (list string) "only successful restored delivery drains the messages" [] (pending_ids ())))
    [ 1; 2 ]
;;

let test_unavailable_ask_survives_other_completed_work ~failure () =
  with_ctx "ask-source-retained" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Intake = Keeper_heartbeat_stimulus_intake in
    let question = match Keeper_ask.question ~question_id:"notes" ~header:"notes"
        ~prompt:"What should happen?" ~choices:[] ~mode:Keeper_ask.Single
        ~free_text:(Keeper_ask.Free_text_allowed { hint = None }) with
      | Ok question -> question
      | Error error -> fail (Keeper_ask.invalid_question_to_string error) in
    let make_ask ask_id = match Keeper_ask.ask ~ask_id ~keeper_name
        ~questions:[question] ~context:"canonical answer delivery"
        ~continuation:(Keeper_continuation_channel.unrouted "fixture")
        ~asked_at:100. () with
      | Ok ask -> ask
      | Error error -> fail (Keeper_ask.invalid_ask_to_string error) in
    let ask = make_ask "retained-answer" in
    (match Keeper_ask_store.record_ask ~base_path ask with
     | Ok () -> () | Error detail -> fail detail);
    let responder : Keeper_ask.responder =
      { surface = Surface_ref.Dashboard { session_id = None }
      ; actor_id = Some "fixture-operator"; display_name = Some "Fixture operator" } in
    (match Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id:ask.ask_id
        ~submissions:["notes", Keeper_ask.Wrote "original canonical answer"]
        ~responder ~now:200. with
     | Ok _ -> () | Error error -> fail (Keeper_ask_store.answer_failure_to_string error));
    let answered : Q.ask_answered =
      { ask_id = ask.ask_id; channel = ask.continuation } in
    let stimulus : Q.stimulus =
      { post_id = Q.ask_answered_post_id answered; urgency = Q.Normal
      ; arrived_at = 201.; payload = Q.Ask_answered answered } in
    let stimulus_id = Keeper_reaction_ledger.stimulus_id_of_event_queue stimulus in
    enqueue_exn ~base_path keeper_name stimulus;
    let original_selection = match
        Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name with
      | Ok [selection] -> selection
      | Ok _ -> fail "fixture should have one exact pending Ask"
      | Error detail -> fail detail in
    let path = Keeper_ask_store.log_path ~base_path ~keeper_name in
    let original = Fs_compat.load_file path in
    let backup = path ^ ".fixture-backup" in
    let open_log = Yojson.Safe.to_string (Keeper_ask.event_to_json (Keeper_ask.Asked ask)) ^ "\n" in
    (match failure with
     | `Unreadable -> Sys.rename path backup; Unix.mkdir path 0o700
     | `Malformed -> Fs_compat.save_file path ("{}\n" ^ original)
     | `Missing_file -> Sys.rename path backup
     | `Missing_rows -> Fs_compat.save_file path ""
     | `Open -> Fs_compat.save_file path open_log
     | `Withdrawn ->
       Fs_compat.save_file path open_log;
       (match Keeper_ask_store.withdraw ~base_path ~keeper_name ~ask_id:ask.ask_id
           ~reason:"fixture withdrawal" ~now:202. with
        | Ok () -> ()
        | Error error -> fail (Keeper_ask_store.withdraw_failure_to_string error)));
    let intake () = Intake.heartbeat_event_intake ~ctx ~meta_after_triage:meta
        in
    (* A store read/decode failure is transient: the same log can read on a
       later heartbeat. A missing log or row and an Open/Withdrawn resolution
       are terminal — the append-only Ask store can never gain the answer this
       pointer names — so intake acknowledges the exact selection instead of
       retaining it. *)
    let terminal = match failure with
      | `Missing_file | `Missing_rows | `Open | `Withdrawn -> true
      | `Unreadable | `Malformed -> false in
    let assert_retry intake =
      let error = match intake.Intake.event_queue_intake_error, failure with
        | Some (Intake.Ask_read_failed (Keeper_ask_store.Log_read_failed _) as error), `Unreadable
        | Some (Intake.Ask_read_failed (Keeper_ask_store.Log_decode_failed _) as error), `Malformed -> error
        | _ -> fail "unavailable Ask was admitted or misclassified" in
      check bool "unavailable Ask is retry, not crashed cycle" false
        (Intake.event_queue_intake_error_counts_as_cycle_failure error);
      check bool "independent scheduling remains permitted" true
        (Keeper_heartbeat_loop.should_run_turn_after_event_intake ~scheduled:true
           ~event_queue_intake_error:intake.event_queue_intake_error);
      check bool "unavailable Ask alone cannot invent a scheduled turn" false
        (Keeper_heartbeat_loop.should_run_turn_after_event_intake ~scheduled:false
           ~event_queue_intake_error:intake.event_queue_intake_error) in
    let assert_no_delivery () =
      (match Keeper_reaction_ledger.event_queue_delivery_seen_for_source_strict_result
          ~base_path ~keeper_name ~not_before:0. ~post_id:stimulus.post_id
          ~stimulus_kind:Keeper_reaction_ledger.Ask_answered with
       | Ok seen -> check bool "failed canonical source has no positive delivery proof" false seen
       | Error error -> fail (Keeper_reaction_ledger.strict_delivery_evidence_error_to_string error));
      match Keeper_reaction_ledger.event_queue_reaction_evidence_result ~base_path
          ~keeper_name ~stimulus_id with
      | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
        check bool "failed canonical source has no Turn_started" false evidence.turn_started_seen;
        check bool "failed canonical source has no ACK" false evidence.event_queue_ack_seen
      | Ok (Keeper_reaction_ledger.Evidence_quarantined _) -> fail "fixture ledger is quarantined"
      | Error error -> fail (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string error) in
    let pending_ids () = match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue -> Q.to_list queue |> List.map (fun (source : Q.stimulus) -> source.post_id)
      | Error detail -> fail detail in
    let assert_terminal_ack intake =
      check bool "terminal ask source is not an intake error" true
        (Option.is_none intake.Intake.event_queue_intake_error);
      check int "terminal ask source contributes no admitted source" 0
        (Keeper_heartbeat_source_batch.count intake.source_batch);
      check int "terminal ask source contributes no observation" 0
        (List.length intake.pending_board_events);
      check bool "terminal ask source contributes no trigger" true
        (intake.event_queue_triggers = []);
      check bool "terminal ack keeps no diagnostic selection" true
        (intake.diagnostic_selection = None);
      check (list string) "terminal ask source leaves the queue" []
        (pending_ids ()) in
    let complete batch =
      Keeper_heartbeat_loop.For_testing.record_replay_owned_turn_started_reactions
        ~ctx ~keeper_name (Keeper_heartbeat_source_batch.stimuli batch);
      match Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
          (Some (completed_outcome meta)) with
      | Keeper_heartbeat_loop.Batch_ack_completed ->
        List.iter (fun selection ->
          match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
              ~base_path keeper_name ~applied_at:1000. ~selection with
          | Ok (Keeper_registry_event_queue.Turn_source_acked
              (Keeper_registry_event_queue.Acked _ | Keeper_registry_event_queue.Already_acked _)) -> ()
          | Ok _ -> fail "completed source was not acknowledged"
          | Error detail -> fail detail)
          (Keeper_heartbeat_source_batch.selections batch)
      | _ -> fail "completed turn did not use normal source settlement" in
    let first = intake () in
    if terminal then assert_terminal_ack first
    else begin
      assert_retry first;
      check int "unavailable Ask contributes no admitted source" 0
        (Keeper_heartbeat_source_batch.count first.source_batch);
      check int "unavailable Ask contributes no observation" 0 (List.length first.pending_board_events);
      check bool "unavailable Ask contributes no trigger" true (first.event_queue_triggers = []);
      check bool "diagnostic keeps the exact original selection" true
        (first.diagnostic_selection = Some original_selection)
    end;
    assert_no_delivery ();
    let sibling : Q.stimulus =
      { post_id = "readable-ask-sibling"; urgency = Q.Low; arrived_at = 202.; payload = Q.Bootstrap } in
    enqueue_exn ~base_path keeper_name sibling;
    let readable_ask_sources = match failure with
      | `Missing_rows | `Open | `Withdrawn ->
        let readable_ask = make_ask "readable-answer" in
        (match Keeper_ask_store.record_ask ~base_path readable_ask with
         | Ok () -> () | Error detail -> fail detail);
        (match Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id:readable_ask.ask_id
            ~submissions:["notes", Keeper_ask.Wrote "independently readable answer"]
            ~responder ~now:203. with
         | Ok _ -> () | Error error -> fail (Keeper_ask_store.answer_failure_to_string error));
        let payload : Q.ask_answered =
          { ask_id = readable_ask.ask_id; channel = readable_ask.continuation } in
        let source : Q.stimulus =
          { post_id = Q.ask_answered_post_id payload; urgency = Q.Normal
          ; arrived_at = 204.; payload = Q.Ask_answered payload } in
        enqueue_exn ~base_path keeper_name source;
        [source]
      | `Unreadable | `Malformed | `Missing_file -> [] in
    let mixed = intake () in
    if terminal then
      check bool "terminal ask source stays settled while siblings dispatch" true
        (Option.is_none mixed.Intake.event_queue_intake_error)
    else assert_retry mixed;
    check (list string) "only readable siblings enter source batch"
      (List.map (fun (source : Q.stimulus) -> source.post_id) (readable_ask_sources @ [sibling]))
      (Keeper_heartbeat_source_batch.stimuli mixed.source_batch
       |> List.map (fun (source : Q.stimulus) -> source.post_id));
    check (list string) "only readable Ask contributes a mixed observation"
      (List.map (fun (source : Q.stimulus) -> source.post_id) readable_ask_sources)
      (List.map (fun (event : Keeper_world_observation.pending_board_event) -> event.post_id)
         mixed.pending_board_events);
    complete mixed.source_batch;
    check (list string) "other completion leaves exact Ask pending"
      (if terminal then [] else [stimulus.post_id]) (pending_ids ());
    assert_no_delivery ();
    (match failure with
     | `Unreadable -> Unix.rmdir path; Sys.rename backup path
     | `Missing_file -> Sys.rename backup path
     | `Malformed | `Missing_rows | `Open | `Withdrawn -> Fs_compat.save_file path original);
    if terminal then begin
      let restored = intake () in
      check bool "restored canonical read has no intake error" true
        (Option.is_none restored.Intake.event_queue_intake_error);
      check (list string) "terminal ack does not resurrect the queue entry" []
        (pending_ids ());
      assert_no_delivery ()
    end else begin
      let restored = intake () in
      check bool "restored canonical read has no retry error" true
        (Option.is_none restored.event_queue_intake_error);
      check (list string) "restored source has exact Ask identity" [stimulus.post_id]
        (Keeper_heartbeat_source_batch.stimuli restored.source_batch
         |> List.map (fun (source : Q.stimulus) -> source.post_id));
      (match restored.pending_board_events with
       | [event] ->
         check string "canonical answer reaches model observation" "notes: original canonical answer" (Option.get event.preview);
         check string "observation stays bound to the original Ask" stimulus.post_id event.post_id
       | _ -> fail "restored canonical answer produced no single observation");
      assert_no_delivery ();
      complete restored.source_batch;
      check (list string) "only restored delivery acknowledges the Ask" [] (pending_ids ());
      match Keeper_reaction_ledger.event_queue_reaction_evidence_result ~base_path
          ~keeper_name ~stimulus_id with
      | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
        check bool "restored delivery records Turn_started" true evidence.turn_started_seen;
        check bool "restored delivery records exact ACK" true evidence.event_queue_ack_seen
      | Ok (Keeper_reaction_ledger.Evidence_quarantined _) -> fail "restored fixture ledger is quarantined"
      | Error error -> fail (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string error)
    end)
;;

let test_missing_prefix_does_not_starve_readable_connector ~cross_conversation () =
  Masc_test_deps.with_file_owned_values
    [ Env_config_keeper.KeeperAdmissionBounds.max_events_env_key, "2" ]
  @@ fun () ->
  with_ctx "connector-missing-prefix" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let messages = List.init 3 (fun index ->
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"same-channel"
        ~message_id:(string_of_int index) ~arrived_at:(Float.of_int (index + 1))
        ~content:(Printf.sprintf "recoverable %d" index)) in
    let path = A.attention_path ~base_path ~keeper_name in
    let original = Fs_compat.load_file path in
    Fs_compat.save_file path "";
    let readable = connector_attention_stimulus ~base_path ~keeper_name
      ~channel_id:(if cross_conversation then "other-channel" else "same-channel") ~message_id:"readable" ~arrived_at:4.
      ~content:"readable after missing prefix" in
    let later = connector_attention_stimulus ~base_path ~keeper_name
      ~channel_id:"later-channel" ~message_id:"later" ~arrived_at:6.
      ~content:"separate conversation" in
    let bootstrap : Q.stimulus =
      { post_id="independent-work"; urgency=Q.Low; arrived_at=5.; payload=Q.Bootstrap } in
    List.iter (enqueue_exn ~base_path keeper_name) (messages @ [readable; bootstrap; later]);
    let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let pending_ids () =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Error detail -> fail detail
      | Ok queue -> Q.to_list queue |> List.map (fun (source : Q.stimulus) -> source.post_id) in
    let complete = complete_batch ~base_path ~keeper_name ~meta in
    let cursor = match Log.Ring.recent ~limit:1 () with
      | entry :: _ -> entry.Log.Ring.seq | [] -> -1 in
    let mixed = intake () in
    let warnings = Log.Ring.recent ~since_seq:cursor ~module_filter:"Keeper" ()
      |> List.filter (fun (entry : Log.Ring.entry) ->
        entry.level = Log.Warn
        && String.starts_with ~prefix:"turn entry: retaining missing connector attention" entry.message) in
    check int "missing backlog produces one aggregate warning" 1 (List.length warnings);
    (* A Discord conversation takes a turn of its own (RFC
       a-keeper-asks-in-discord-and-edits-its-own-post D1): the readable row
       passes the missing prefix alone, and the independent work waits for the
       next turn instead of joining it. *)
    check (list string) "the readable connector passes a missing prefix in a turn of its own"
      [readable.post_id]
      (Keeper_heartbeat_source_batch.stimuli mixed.source_batch
       |> List.map (fun (source : Q.stimulus) -> source.post_id));
    check (list string) "readable connector body reaches the turn"
      ["readable after missing prefix"]
      (List.map (fun (event : Keeper_world_observation.pending_board_event) -> (Option.get event.preview))
         mixed.pending_board_events);
    complete mixed.source_batch;
    check (list string) "unrelated completion retains all missing pointers and the independent work"
      (List.map (fun (source : Q.stimulus) -> source.post_id) (messages @ [bootstrap; later])) (pending_ids ());
    Fs_compat.save_file path (original ^ Fs_compat.load_file path);
    let first = intake () in
    check (list string) "restored prefix delivers within the admission bound"
      ["recoverable 0"; "recoverable 1"]
      (List.map (fun (event : Keeper_world_observation.pending_board_event) -> (Option.get event.preview))
         first.pending_board_events);
    complete first.source_batch;
    let last = intake () in
    check (list string) "remaining restored body is delivered"
      ["recoverable 2"]
      (List.map (fun (event : Keeper_world_observation.pending_board_event) -> (Option.get event.preview))
         last.pending_board_events);
    complete last.source_batch;
    check (list string) "another conversation was not mixed with restored messages"
      [bootstrap.post_id; later.post_id] (pending_ids ());
    let independent = intake () in
    check (list string) "the independent work takes the next turn without the other conversation"
      [bootstrap.post_id]
      (Keeper_heartbeat_source_batch.stimuli independent.source_batch
       |> List.map (fun (source : Q.stimulus) -> source.post_id));
    complete independent.source_batch;
    let separate = intake () in
    check (list string) "later conversation gets its own delivery"
      ["separate conversation"]
      (List.map (fun (event : Keeper_world_observation.pending_board_event) -> (Option.get event.preview))
         separate.pending_board_events);
    complete separate.source_batch;
    check (list string) "restored successful deliveries ACK the remaining sources" [] (pending_ids ()))
;;

(* A shared store failure needs one diagnostic, regardless of backlog size.
   The independent source behind that backlog must still reach the next turn. *)
let test_failed_connector_batch_skips_shared_store_without_starving_other_work () =
  Masc_test_deps.with_file_owned_values
    [ Env_config_keeper.KeeperAdmissionBounds.max_events_env_key, "2" ]
  @@ fun () ->
  with_ctx "connector-failed-backlog" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let messages = List.init 5 (fun index ->
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"failed-batch"
        ~message_id:(string_of_int index) ~arrived_at:(Float.of_int (index + 1))
        ~content:(Printf.sprintf "retained body %d" index)) in
    let bootstrap : Q.stimulus =
      { post_id="independent-after-backlog";urgency=Q.Low;arrived_at=10.;payload=Q.Bootstrap } in
    List.iter (enqueue_exn ~base_path keeper_name) (messages @ [bootstrap]);
    let path = A.attention_path ~base_path ~keeper_name in
    Fs_compat.save_file path (Fs_compat.load_file path ^ "{");
    let cursor = match Log.Ring.recent ~limit:1 () with
      | entry :: _ -> entry.Log.Ring.seq | [] -> -1 in
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let warnings = Log.Ring.recent ~since_seq:cursor ~module_filter:"Keeper" ()
      |> List.filter (fun (entry : Log.Ring.entry) -> entry.level = Log.Warn) in
    check int "one shared read failure emits one warning, not one per pending message"
      1 (List.length warnings);
    check (list string) "independent work behind unread backlog is admitted"
      [bootstrap.post_id]
      (Keeper_heartbeat_source_batch.stimuli intake.source_batch
       |> List.map (fun (source : Q.stimulus) -> source.post_id));
    check int "intake preserves every durable source" 6
      (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
       |> Result.map Q.length |> Result.value ~default:(-1)))
;;

(* Two conversations write while the Keeper works, and their two wakes are one.
   A turn answers one conversation. The turn that ends opens the next one for the
   message it left, however ordinary that message is. *)
let test_a_message_of_another_conversation_opens_the_next_turn () =
  let module Loop = Keeper_heartbeat_loop in
  with_ctx "connector-two-conversations" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let write channel_id arrived_at =
      let message =
        connector_attention_stimulus ~base_path ~keeper_name ~channel_id ~message_id:"1"
          ~arrived_at ~content:("written in " ^ channel_id)
      in
      enqueue_exn ~base_path keeper_name message;
      message.post_id
    in
    let first = write "first-channel" 1. in
    let second = write "second-channel" 2. in
    let turn ~answers ~another =
      let taken =
        (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake ~ctx ~meta_after_triage:meta)
          .source_batch
      in
      check (list string) "one conversation is answered" answers
        (List.map (fun (source : Q.stimulus) -> source.post_id)
           (Keeper_heartbeat_source_batch.stimuli taken));
      let settled =
        Loop.settle_turn_batch
          ~complete:(fun selection ->
            Keeper_registry_event_queue.terminalize_pending_turn_completed_result ~base_path
              keeper_name ~applied_at:1000. ~selection
            |> Loop.turn_terminal_settlement ~label:"fixture"
            |> Option.some)
          (Keeper_heartbeat_source_batch.selections taken)
      in
      check bool "the next turn opens at once" another
        (Loop.For_testing.next_cycle_starts_now ~after_failure:None ~rollover:Loop.No_rollover
           ~stimuli_acked:(Loop.batch_settled settled)
           ~pending_stimulus:(fun () ->
             Loop.For_testing.pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false))
    in
    turn ~answers:[ first ] ~another:true;
    turn ~answers:[ second ] ~another:false)
;;

(* A row whose message the log does not hold stays queued for an operator. No
   turn can take it, so the end of a turn opens none for it. *)
let test_a_message_its_log_does_not_hold_opens_no_turn () =
  with_ctx "connector-message-gone" (fun ~base_path ~keeper_name ~meta:_ ~ctx ->
    let pending () =
      Keeper_heartbeat_loop.For_testing.pending_stimulus_remains ~ctx ~keeper_name
        ~waiting_for_slack:false
    in
    let kept =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"a-channel"
        ~message_id:"1" ~arrived_at:1. ~content:"kept"
    in
    enqueue_exn ~base_path keeper_name
      { kept with
        post_id = "gone"
      ; payload =
          Q.Connector_attention
            { event_id = "gone"
            ; channel = Option.get (Q.connector_attention_channel kept.payload)
            }
      };
    check bool "a message that is gone" false (pending ());
    enqueue_exn ~base_path keeper_name kept;
    check bool "a message that is there" true (pending ()))
;;

(* What waiting channel messages ask for, read at the end of a turn and by the
   Keeper's group. A post that called the owner asks for a turn while a cable
   brings it. A log that holds a damaged row answers nothing until somebody
   repairs it. A read that failed may work the next time. *)
let test_a_waiting_message_asks_for_a_turn_that_can_take_it () =
  with_ctx "connector-asks" (fun ~base_path ~keeper_name ~meta:_ ~ctx ->
    let asks what answer =
      check (pair bool bool) what (answer, answer)
        ( Keeper_heartbeat_loop.For_testing.pending_stimulus_remains ~ctx ~keeper_name
            ~waiting_for_slack:false
        , match Patchbay_group_rosters.keeper_status ~base_path keeper_name with
          | Patchbay_engine.Member_busy -> true
          | Patchbay_engine.Member_idle -> false
          | Patchbay_engine.Member_stopped -> fail "the Keeper of this case runs" )
    in
    let cable = write_owner_call_patch ~base_path ~keeper_name in
    enqueue_exn ~base_path keeper_name
      (owner_call_stimulus ~base_path ~keeper_name ~arrived_at:1.);
    cable `On;
    asks "a cable brings the post" true;
    cable `Off;
    asks "its cable is off" false;
    cable `Unread;
    asks "its cable cannot be read" false;
    enqueue_exn ~base_path keeper_name
      (connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"a-channel"
         ~message_id:"1" ~arrived_at:2. ~content:"needs no cable");
    asks "a message that needs no cable waits behind it" true;
    (* One that was made more urgent, so the Keeper's tick looks at it too. *)
    enqueue_exn ~base_path keeper_name
      { (connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"a-channel"
           ~message_id:"2" ~arrived_at:3. ~content:"at the next tick") with
        urgency = Q.Normal
      };
    let path = A.attention_path ~base_path ~keeper_name in
    let whole = Fs_compat.load_file path in
    Fs_compat.save_file path (whole ^ "{");
    asks "the log holds a damaged row" false;
    Fs_compat.save_file path whole;
    let kept = path ^ ".kept" in
    Sys.rename path kept;
    (* A link to itself: the file is there and cannot be opened. *)
    Unix.symlink path path;
    Fun.protect
      ~finally:(fun () ->
        Unix.unlink path;
        Sys.rename kept path)
      (fun () ->
        asks "the log cannot be opened now" true;
        check bool "the next tick reads it again" true
          (Keeper_heartbeat_loop.For_testing.pending_at_tick_stimulus_remains ~ctx ~keeper_name
             ~waiting_for_slack:false)))
;;

(* A post whose cable is off is retired, and one whose cable cannot be read
   waits. Neither chooses the conversation of the turn, so the message of
   another conversation behind it is taken. *)
let test_a_post_no_cable_brings_chooses_no_conversation cable ~left () =
  with_ctx "connector-no-cable" (fun ~base_path ~keeper_name ~meta ~ctx ->
    write_owner_call_patch ~base_path ~keeper_name cable;
    let call = owner_call_stimulus ~base_path ~keeper_name ~arrived_at:1. in
    let behind =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"another"
        ~message_id:"1" ~arrived_at:2. ~content:"read me"
    in
    List.iter (enqueue_exn ~base_path keeper_name) [ call; behind ];
    let ids = List.map (fun (source : Q.stimulus) -> source.post_id) in
    let taken =
      (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake ~ctx ~meta_after_triage:meta)
        .source_batch
    in
    check (list string) "the turn takes the message behind it" [ behind.post_id ]
      (ids (Keeper_heartbeat_source_batch.stimuli taken));
    check (list string) "what is left in the queue"
      (match left with
       | `The_message -> [ behind.post_id ]
       | `Both -> [ call.post_id; behind.post_id ])
      (match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
       | Ok queue -> ids (Q.to_list queue)
       | Error detail -> fail detail))
;;

let suites =
  [ ( "rows that cannot be read"
    , [ test_case "missing connector file survives other completion and restoration" `Quick
            (test_unread_connector_sources_survive_other_completed_work ~failure:`Missing_file)
      ; test_case "missing connector rows survive other completion and restoration" `Quick
            (test_unread_connector_sources_survive_other_completed_work ~failure:`Missing_rows)
      ; test_case "missing prefix does not starve a readable connector" `Quick
            (test_missing_prefix_does_not_starve_readable_connector ~cross_conversation:false)
      ; test_case "missing conversation does not starve another readable conversation" `Quick
            (test_missing_prefix_does_not_starve_readable_connector ~cross_conversation:true)
      ; test_case "shared connector read failure skips backlog and admits independent work" `Quick
            test_failed_connector_batch_skips_shared_store_without_starving_other_work
      ; test_case "a message of another conversation opens the next turn" `Quick
            test_a_message_of_another_conversation_opens_the_next_turn
      ; test_case "a message its log does not hold opens no turn" `Quick
            test_a_message_its_log_does_not_hold_opens_no_turn
      ; test_case "a waiting message asks for a turn that can take it" `Quick
            test_a_waiting_message_asks_for_a_turn_that_can_take_it
      ; test_case "a post whose cable is off chooses no conversation" `Quick
            (test_a_post_no_cable_brings_chooses_no_conversation `Off ~left:`The_message)
      ; test_case "a post whose cable cannot be read chooses no conversation" `Quick
            (test_a_post_no_cable_brings_chooses_no_conversation `Unread ~left:`Both)
      ; test_case "torn connector store survives other completed work and restoration" `Quick
            (test_unread_connector_sources_survive_other_completed_work ~failure:`Torn_tail)
      ; test_case "unreadable connector store survives other completed work and restoration" `Quick
            (test_unread_connector_sources_survive_other_completed_work ~failure:`Unreadable)
      ; test_case "unreadable Ask stays pending through sibling completion and canonical restoration" `Quick
            (test_unavailable_ask_survives_other_completed_work ~failure:`Unreadable)
      ; test_case "malformed Ask stays pending through sibling completion and canonical restoration" `Quick
            (test_unavailable_ask_survives_other_completed_work ~failure:`Malformed)
      ; test_case "missing Ask log is terminally acknowledged and not re-enqueued" `Quick
            (test_unavailable_ask_survives_other_completed_work ~failure:`Missing_file)
      ; test_case "missing Ask row is terminally acknowledged and not re-enqueued" `Quick
            (test_unavailable_ask_survives_other_completed_work ~failure:`Missing_rows)
      ; test_case "open Ask is terminally acknowledged and not re-enqueued" `Quick
            (test_unavailable_ask_survives_other_completed_work ~failure:`Open)
      ; test_case "withdrawn Ask is terminally acknowledged and not re-enqueued" `Quick
            (test_unavailable_ask_survives_other_completed_work ~failure:`Withdrawn)
      ] )
  ]
