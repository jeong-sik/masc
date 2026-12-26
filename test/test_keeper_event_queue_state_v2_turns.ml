open Test_keeper_event_queue_state_v2_fixture

module Queue = Keeper_event_queue
module State = Keeper_event_queue_state
module Persistence = Keeper_event_queue_persistence
module Keeper_reaction_ledger = Masc.Keeper_reaction_ledger
module Registry_event_queue = Masc.Keeper_registry_event_queue

(* v18 hard cut: an old-shape pending entry (no [checkpoint_retentions]) must
   not decode — a default would silently resurrect an uncounted retention. *)
let test_pending_entry_hard_cut_rejects_pre_v19_shape () =
  let strip_retention_field (json : Yojson.Safe.t) : Yojson.Safe.t =
    match json with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if not (String.equal key "pending") then key, value
              else
                ( key
                , match value with
                  | `List entries ->
                    `List
                      (List.map
                         (fun entry ->
                            match entry with
                            | `Assoc entry_fields ->
                              `Assoc
                                (List.filter
                                   (fun (name, _) ->
                                      not
                                        (String.equal
                                           name
                                           "checkpoint_retentions"))
                                   entry_fields)
                            | other -> other)
                         entries)
                  | other -> other ))
           fields)
    | other -> other
  in
  let state = State.with_pending (queue [ stimulus "legacy" 1.0 ]) State.empty in
  let stripped = strip_retention_field (State.to_yojson state) in
  (match State.of_yojson stripped with
   | Error _ -> () (* exact-field decode refuses the pre-v19 shape *)
   | Ok _ -> Alcotest.fail "pre-v19 pending entry decoded");
  let round_tripped =
    State.to_yojson
      (State.with_pending (queue [ stimulus "counted" 1.0 ]) State.empty)
    |> fun json ->
    (match State.of_yojson json with
     | Ok state -> state
     | Error detail -> Alcotest.failf "round trip failed: %s" detail)
  in
  (match State.pending_selections round_tripped with
   | [ entry ] ->
     Alcotest.(check int) "fresh entry round-trips with zero retentions" 0
       entry.checkpoint_retentions
   | _ -> Alcotest.fail "round trip lost the pending entry")
;;

let test_snapshot_commit_observer_exactly_once_and_failure_isolated () =
  with_temp_dir "keeper-event-queue-observer-snapshot" (fun base_path ->
    let keeper_name = "snapshot-observer-keeper" in
    let source = stimulus "observer-source" 1.0 in
    let notifications = ref 0 in
    with_state_change_observer
      (fun () -> incr notifications)
      (fun () ->
         (match
            Persistence.enqueue_stimulus_if_absent_result
              ~base_path
              ~keeper_name
              source
          with
          | Ok Persistence.Enqueued -> ()
          | Ok Persistence.Already_present ->
            Alcotest.fail "first source enqueue was reported as already present"
          | Error detail -> Alcotest.fail detail);
         Alcotest.(check int) "snapshot commit notifies once" 1 !notifications;
         (match
            Persistence.enqueue_stimulus_if_absent_result
              ~base_path
              ~keeper_name
              source
          with
          | Ok Persistence.Already_present -> ()
          | Ok Persistence.Enqueued ->
            Alcotest.fail "duplicate source enqueue committed again"
          | Error detail -> Alcotest.fail detail);
         Alcotest.(check int) "no-op enqueue does not notify" 1 !notifications);
    let second = stimulus "observer-failure-source" 2.0 in
    with_state_change_observer
      (fun () -> failwith "synthetic observer failure")
      (fun () ->
         (match
            Persistence.enqueue_stimulus_if_absent_result
              ~base_path
              ~keeper_name
              second
          with
          | Ok Persistence.Enqueued -> ()
          | Ok Persistence.Already_present ->
            Alcotest.fail "observer failure source already existed"
          | Error detail ->
            Alcotest.failf "observer failure relabelled committed enqueue: %s" detail);
         let pending =
           Persistence.load_pending_result ~base_path ~keeper_name
           |> require_ok "load committed source after observer failure"
         in
         Alcotest.(check (list string))
           "observer failure preserves committed snapshot"
           [ "observer-source"; "observer-failure-source" ]
           (post_ids pending)))
;;

(* Observed 2026-08-22: two Immediate completion_authority_rejected
   stimuli sat at queue_index 41 and 48 behind forty Normal entries because
   enqueue only appended. Urgency is a property of the pending list. *)
let test_immediate_arrival_precedes_pending_normal_entries () =
  with_temp_dir "keeper-pending-urgency-arrival" (fun base_path ->
    let keeper_name = "urgency-keeper" in
    let immediate =
      { (stimulus "urgent" 3.0) with urgency = Queue.Immediate }
    in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      let pending = Queue.enqueue pending (stimulus "first" 1.0) in
      let pending = Queue.enqueue pending (stimulus "second" 2.0) in
      Queue.enqueue pending immediate)
    |> require_ok "seed pending with a late Immediate arrival";
    let restarted =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "restart load"
    in
    Alcotest.(check (list string))
      "Immediate arrival is selected first; Normal entries keep arrival order"
      [ "urgent"; "first"; "second" ]
      (post_ids restarted);
    let selected =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "select head"
      |> require_some "head selection"
    in
    Alcotest.(check string)
      "head is the Immediate entry"
      "urgent"
      selected.source.Queue.post_id)
;;

let test_durable_reprioritize_is_source_incarnation_fenced () =
  with_temp_dir "keeper-event-reprioritize" (fun base_path ->
    let keeper_name = "priority-keeper" in
    let first = stimulus "shared-post" 1.0 in
    let second =
      { (stimulus "shared-post" 2.0) with urgency = Queue.Low }
    in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      let pending = Queue.enqueue pending first in
      Queue.enqueue pending second)
    |> require_ok "seed durable priority queue";
    let state =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "load priority state"
    in
    let selection =
      select_ready
        ~now:(Unix.gettimeofday ())
        ~ready:(Queue.stimulus_identity_equal second)
        state
      |> require_some "select exact priority source"
    in
    let source_ref = State.source_snapshot_ref selection.source in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending (stimulus "unrelated" 3.0))
    |> require_ok "enqueue unrelated source";
    let state_after_unrelated =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "load state after unrelated enqueue"
    in
    let resolved =
      State.resolve_pending_selection
        ~source_ref
        ~source_incarnation:selection.admitted_revision
        state_after_unrelated
      |> require_ok "resolve selection after unrelated enqueue"
    in
    Alcotest.(check bool)
      "opaque source ref resolves the exact same-post source"
      true
      (resolved = selection);
    let revision_before_priority = State.revision state_after_unrelated in
    let applied_revision =
      Persistence.reprioritize_pending_result
        ~base_path
        ~keeper_name
        ~selection
        ~urgency:Queue.Immediate
        ()
      |> require_ok "reprioritize exact source"
    in
    Alcotest.(check int64)
      "priority change advances revision once"
      (Int64.succ revision_before_priority)
      applied_revision;
    let restarted_state =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "restart priority load"
    in
    Alcotest.(check (list string))
      "same post id remains independently addressable"
      [ "shared-post"; "shared-post"; "unrelated" ]
      (post_ids (State.pending restarted_state));
    Alcotest.(check (list (float 0.0)))
      "priority change preserves the distinct same-post source"
      [ 2.0; 1.0; 3.0 ]
      (State.pending restarted_state
       |> Queue.to_list
       |> List.map (fun (item : Queue.stimulus) -> item.arrived_at));
    match
      Persistence.reprioritize_pending_result
        ~base_path
        ~keeper_name
        ~selection
        ~urgency:Queue.Low
        ()
    with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "stale priority source incarnation was accepted")
;;

let test_durable_turn_terminal_restart () =
  with_temp_dir "keeper-turn-terminal-restart" (fun base_path ->
    let keeper_name = "turn-terminal-keeper" in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      let pending = Queue.enqueue pending (stimulus "terminal" 1.0) in
      Queue.enqueue pending (stimulus "unrelated" 2.0))
    |> require_ok "seed turn pending";
    let selection =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "peek turn source"
      |> require_some "turn selection"
    in
    Persistence.terminalize_pending_turn_completed_result
      ~base_path
      ~keeper_name
      ~applied_at:3.0
      ~selection
      ()
    |> require_ok "commit turn terminal receipt"
    |> ignore;
    let restarted =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "restart turn state"
    in
    Alcotest.(check (list string))
      "only unrelated source remains runnable"
      [ "unrelated" ]
      (post_ids (State.pending restarted));
    (match State.transition_outbox restarted with
     | [ { stimuli = [ retained ]; _ } ] ->
       Alcotest.(check bool)
         "restart retains exact failed source in WAL"
         true
         (retained = selection.source)
     | _ ->
       Alcotest.fail
         "restart did not retain exactly one source-bearing turn receipt");
    Persistence.project_transition_outbox_result
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> true)
      ~base_path
      ~keeper_name
    |> require_ok "project turn terminal receipt";
    (match
       Persistence.terminalize_pending_turn_completed_result
         ~base_path
         ~keeper_name
         ~applied_at:4.0
         ~selection
         ()
       |> require_ok "replay projected turn after restart"
     with
     | Persistence.Turn_terminal_committed (Persistence.Transition_already_applied _) -> ()
     | Persistence.Turn_terminal_committed
         ( Persistence.Transition_applied _
         | Persistence.Transition_committed_followup_failed _ ) ->
       Alcotest.fail "projected turn replay committed twice"
     | Persistence.Turn_selection_withdrawn ->
       Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending selection.source)
    |> require_ok "re-enqueue identical source";
    (match
       Persistence.ack_pending_result
         ~base_path
         ~keeper_name
         ~selection
         ()
     with
     | Error _ -> ()
     | Ok () ->
       Alcotest.fail "old successful-turn selection ACKed a later incarnation");
    (match
       Persistence.terminalize_pending_turn_completed_result
         ~base_path
         ~keeper_name
         ~applied_at:4.5
         ~selection
         ()
     with
     | Ok (Persistence.Turn_terminal_committed (Persistence.Transition_already_applied _)) ->
       ()
     | Ok
         (Persistence.Turn_terminal_committed
            ( Persistence.Transition_applied _
            | Persistence.Transition_committed_followup_failed _ ))
     | Error _ ->
       Alcotest.fail "projected replay did not return its original receipt"
     | Ok Persistence.Turn_selection_withdrawn ->
       Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
    let later_selection =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(Queue.stimulus_identity_equal selection.source)
      |> require_ok "select re-enqueued identical source"
      |> require_some "later identical selection"
    in
    (match
       Persistence.terminalize_pending_turn_completed_result
         ~base_path
         ~keeper_name
         ~applied_at:5.0
         ~selection:later_selection
         ()
       |> require_ok "terminalize later identical source"
     with
     | Persistence.Turn_terminal_committed (Persistence.Transition_applied _) -> ()
     | Persistence.Turn_terminal_committed
         ( Persistence.Transition_already_applied _
         | Persistence.Transition_committed_followup_failed _ ) ->
       Alcotest.fail "later identical source did not commit a new terminal receipt"
     | Persistence.Turn_selection_withdrawn ->
       Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
    let final_pending =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "reload after later identical source"
    in
    Alcotest.(check (list string))
      "later identical source is removed"
      [ "unrelated" ]
      (post_ids final_pending))
;;

let test_durable_inflight_selection_rejects_reinserted_source () =
  with_temp_dir "keeper-pending-incarnation" (fun base_path ->
    let keeper_name = "inflight-keeper" in
    let source = stimulus "same-source" 1.0 in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending source)
    |> require_ok "seed in-flight source";
    let stale_selection =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "select first source incarnation"
      |> require_some "first source selection"
    in
    Persistence.ack_pending_result
      ~base_path
      ~keeper_name
      ~selection:stale_selection
      ()
    |> require_ok "remove first source incarnation";
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending source)
    |> require_ok "reinsert exact source";
    (match
       Persistence.ack_pending_result
         ~base_path
         ~keeper_name
         ~selection:stale_selection
         ()
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "stale selection ACKed reinserted source");
    (match
       Persistence.terminalize_pending_turn_completed_result
         ~base_path
         ~keeper_name
         ~applied_at:3.0
         ~selection:stale_selection
         ()
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "stale turn terminalized reinserted source");
    let pending =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "reload reinserted source"
    in
    Alcotest.(check (list string))
      "reinserted source remains pending"
      [ "same-source" ]
      (post_ids pending))
;;

let test_durable_completed_turn_projects_reaction_ack () =
  with_temp_dir "keeper-completed-turn-terminal" (fun base_path ->
    let keeper_name = "completed-turn-keeper" in
    let source = stimulus "completed" 1.0 in
    Keeper_reaction_ledger.record_event_queue_stimulus
      ~base_path
      ~keeper_name
      source;
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending source)
    |> require_ok "seed completed turn pending";
    let selection =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "select completed turn source"
      |> require_some "completed turn selection"
    in
    let receipt =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path
          ~keeper_name
          ~applied_at:3.0
          ~selection
          ()
        |> require_ok "commit completed turn receipt"
      with
      | Persistence.Turn_terminal_committed
          ( Persistence.Transition_applied receipt
          | Persistence.Transition_already_applied receipt ) ->
        receipt
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_committed_followup_failed { detail; _ }) ->
        Alcotest.fail detail
      | Persistence.Turn_selection_withdrawn ->
        Alcotest.fail "turn terminal unexpectedly found its selection withdrawn"
    in
    Keeper_reaction_ledger.project_event_queue_transition_outbox_result
      ~base_path
      ~keeper_name
      ~expected_transition_id:receipt.transition_id
    |> require_ok "project completed turn reaction";
    let restarted =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "restart completed turn state"
    in
    Alcotest.(check int)
      "completed source stays removed after restart"
      0
      (Queue.length (State.pending restarted));
    Alcotest.(check int)
      "completed reaction retires outbox"
      0
      (List.length (State.transition_outbox restarted));
    let stimulus_id = Keeper_reaction_ledger.stimulus_id_of_event_queue source in
    match
      Keeper_reaction_ledger.event_queue_reaction_evidence_result
        ~base_path
        ~keeper_name
        ~stimulus_id
    with
    | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
      Alcotest.(check bool)
        "completed turn has durable ACK evidence"
        true
        evidence.event_queue_ack_seen
    | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
      Alcotest.fail "completed turn evidence was quarantined"
    | Error error ->
      Alcotest.fail
        (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string error))
;;

let test_owner_terminalizes_consecutive_turns_without_projection_gap () =
  with_temp_dir "keeper-owner-consecutive-terminal" (fun base_path ->
    let keeper_name = "consecutive-turn-keeper" in
    let first = stimulus "first" 1.0 in
    let second = stimulus "second" 2.0 in
    List.iter
      (Keeper_reaction_ledger.record_event_queue_stimulus
         ~base_path
         ~keeper_name)
      [ first; second ];
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue (Queue.enqueue pending first) second)
    |> require_ok "seed consecutive turn sources";
    let terminalize applied_at =
      let selection =
        select_queue_entry
          ~base_path
          ~keeper_name
          ~now:(Unix.gettimeofday ())
          ~ready:(fun _ -> true)
        |> require_ok "select consecutive turn source"
        |> require_some "consecutive turn selection"
      in
      match
        Registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path
          keeper_name
          ~applied_at
          ~selection
      with
      | Ok
          (Registry_event_queue.Turn_source_acked
             (Registry_event_queue.Acked _ | Registry_event_queue.Already_acked _))
        -> ()
      | Ok
          (Registry_event_queue.Turn_source_acked
             (Registry_event_queue.Ack_committed_followup_failed
                { detail; _ })) ->
        Alcotest.fail detail
      | Ok Registry_event_queue.Turn_selection_withdrawn ->
        Alcotest.fail "turn terminal unexpectedly found its selection withdrawn"
      | Error detail -> Alcotest.fail detail
    in
    terminalize 3.0;
    terminalize 4.0;
    let settled =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "reload consecutive turn state"
    in
    Alcotest.(check int)
      "both successful turns leave no pending source"
      0
      (Queue.length (State.pending settled));
    Alcotest.(check int)
      "owner projects each terminal receipt before the next turn"
      0
      (List.length (State.transition_outbox settled)))
;;

let suites =
  [ ( "turns and selections"
    , [ Alcotest.test_case
            "Immediate arrival precedes pending Normal entries"
            `Quick
            test_immediate_arrival_precedes_pending_normal_entries
      ; Alcotest.test_case
            "durable reprioritize is source incarnation fenced"
            `Quick
            test_durable_reprioritize_is_source_incarnation_fenced
      ; Alcotest.test_case
            "durable turn terminal receipt restart"
            `Quick
            test_durable_turn_terminal_restart
      ; Alcotest.test_case
            "durable completed turn projects reaction ACK"
            `Quick
            test_durable_completed_turn_projects_reaction_ack
      ; Alcotest.test_case
            "owner terminalizes consecutive turns without projection gap"
            `Quick
            test_owner_terminalizes_consecutive_turns_without_projection_gap
      ; Alcotest.test_case
            "durable in-flight selection rejects reinserted source"
            `Quick
            test_durable_inflight_selection_rejects_reinserted_source
      ; Alcotest.test_case
            "snapshot commit observer is exact and isolated"
            `Quick
            test_snapshot_commit_observer_exactly_once_and_failure_isolated
      ; Alcotest.test_case
            "pending entry hard cut rejects pre-v19 shape"
            `Quick
            test_pending_entry_hard_cut_rejects_pre_v19_shape
      ] )
  ]
