open Test_keeper_event_queue_state_v2_fixture

module Queue = Keeper_event_queue
module State = Keeper_event_queue_state
module Persistence = Keeper_event_queue_persistence

let test_peek_keeps_pending_authoritative () =
  let state =
    State.empty
    |> State.with_revision 7L
    |> State.with_pending (queue [ stimulus "first" 1.0; stimulus "second" 2.0 ])
  in
  let selected = select state in
  Alcotest.(check string)
    "selected exact head"
    "first"
    selected.source.post_id;
  Alcotest.(check (list string))
    "peek does not dequeue"
    [ "first"; "second" ]
    (post_ids (State.pending state));
  Alcotest.(check int64) "peek does not revise" 7L (State.revision state)
;;

let test_exact_ack_removes_only_selected_identity () =
  let first = stimulus "approval-a" 1.0 in
  let second = stimulus "approval-b" 2.0 in
  let state = State.with_pending (queue [ first; second ]) State.empty in
  let selected = select state in
  let acked = State.ack_pending ~selection:selected state |> require_ok "exact ack" in
  Alcotest.(check (list string))
    "distinct source remains"
    [ "approval-b" ]
    (post_ids (State.pending acked))
;;

(* #31597: before any non-immediate turn has completed, [Normal] takes
   precedence over [Low] regardless of wall-clock timestamps. *)
let test_fresh_state_prefers_normal_before_low () =
  let low = { (stimulus "low-item" 0.0) with urgency = Queue.Low } in
  let normal = stimulus "normal-item" 1000.0 in
  let state = State.with_pending (queue [ low; normal ]) State.empty in
  let selected =
    select_ready ~now:100_000.0 ~ready:(fun _ -> true) state
    |> require_some "pending selection"
  in
  Alcotest.(check string)
    "initial state prefers Normal over Low without wall-clock aging"
    "normal-item"
    selected.source.post_id
;;

(* Once one [Normal] entry is served, deterministic alternation selects a ready
   [Low] entry on the very next non-immediate turn (even at [now = 0.0] with a
   second [Normal] entry waiting), and survives durable snapshot reload. *)
let test_normal_ack_alternates_to_low_without_aging_wait () =
  let low = { (stimulus "low-item" 0.0) with urgency = Queue.Low } in
  let normal_a = stimulus "normal-a" 0.0 in
  let normal_b = stimulus "normal-b" 0.0 in
  let state = State.with_pending (queue [ low; normal_a; normal_b ]) State.empty in
  let first =
    select_ready ~now:0.0 ~ready:(fun _ -> true) state
    |> require_some "first selection"
  in
  Alcotest.(check string) "first turn picks Normal" "normal-a" first.source.post_id;
  let staged, receipt =
    match
      State.terminalize_pending_turn_completed ~applied_at:1.0 ~selection:first state
      |> require_ok "complete first Normal turn"
    with
    | next, State.Transition_applied receipt -> next, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "fresh completion must apply"
  in
  let projected =
    State.mark_transition_projected
      ~transition_id:receipt.transition_id
      ~retain_previous:(fun _ -> false)
      staged
    |> require_ok "project first Normal completion"
  in
  let reloaded =
    State.to_yojson projected
    |> State.of_yojson
    |> require_ok "reload state after Normal completion"
  in
  let second =
    select_ready ~now:0.0 ~ready:(fun _ -> true) reloaded
    |> require_some "second selection after Normal completion"
  in
  Alcotest.(check string)
    "second turn alternates to Low at zero elapsed wall-clock time"
    "low-item"
    second.source.post_id;
  let after_low =
    State.ack_pending ~selection:second reloaded
    |> require_ok "ack Low turn"
  in
  let third =
    select_ready ~now:0.0 ~ready:(fun _ -> true) after_low
    |> require_some "third selection after Low ack"
  in
  Alcotest.(check string)
    "third turn alternates back to remaining Normal"
    "normal-b"
    third.source.post_id
;;

(* Alternation promotes [Low] ahead of [Normal] after a [Normal] turn, but
   never ahead of [Immediate]. Serving [Immediate] preserves the pending
   non-immediate alternation state so [Low] still runs next. *)
let test_low_alternation_never_preempts_immediate () =
  let normal = stimulus "normal-item" 0.0 in
  let low = { (stimulus "low-item" 0.0) with urgency = Queue.Low } in
  let immediate =
    { (stimulus "immediate-item" 5000.0) with urgency = Queue.Immediate }
  in
  let state = State.with_pending (queue [ normal; low ]) State.empty in
  let first_normal = select ~now:0.0 state in
  let after_normal =
    State.ack_pending ~selection:first_normal state
    |> require_ok "ack Normal to arm Low preference"
  in
  let with_immediate =
    State.with_pending (queue [ low; immediate; normal ]) after_normal
  in
  let selected_immediate =
    select_ready ~now:0.0 ~ready:(fun _ -> true) with_immediate
    |> require_some "Immediate selection"
  in
  Alcotest.(check string)
    "Immediate preempts preferred Low"
    "immediate-item"
    selected_immediate.source.post_id;
  let after_immediate =
    State.ack_pending ~selection:selected_immediate with_immediate
    |> require_ok "ack Immediate"
  in
  let next_non_immediate =
    select_ready ~now:0.0 ~ready:(fun _ -> true) after_immediate
    |> require_some "post-Immediate selection"
  in
  Alcotest.(check string)
    "Low preference survives intervening Immediate turn"
    "low-item"
    next_non_immediate.source.post_id
;;

(* Same-urgency [Low] entries keep FIFO arrival order and respect
   [defer_pending_batch] lane rotation regardless of [arrived_at] timestamps. *)
let test_multiple_low_entries_keep_fifo_and_defer_order () =
  let low_a = { (stimulus "low-a" 0.0) with urgency = Queue.Low } in
  let low_b = { (stimulus "low-b" 100.0) with urgency = Queue.Low } in
  let state = State.with_pending (queue [ low_a; low_b ]) State.empty in
  let first =
    select_ready ~now:0.0 ~ready:(fun _ -> true) state
    |> require_some "first pending selection"
  in
  Alcotest.(check string) "earlier-arrived Low is picked first" "low-a" first.source.post_id;
  let deferred, _ =
    State.defer_pending_batch ~selections:[ first ] state |> require_ok "defer first Low"
  in
  let after_defer =
    select_ready ~now:0.0 ~ready:(fun _ -> true) deferred
    |> require_some "selection after defer"
  in
  Alcotest.(check string)
    "deferring head Low rotates lane to low-b despite low-a having smaller arrived_at"
    "low-b"
    after_defer.source.post_id;
  let acked =
    State.ack_pending ~selection:after_defer deferred |> require_ok "ack low-b"
  in
  let second =
    select_ready ~now:0.0 ~ready:(fun _ -> true) acked
    |> require_some "remaining Low selection"
  in
  Alcotest.(check string) "deferred low-a is picked next" "low-a" second.source.post_id
;;

let test_pending_collapses_duplicate_source_identity () =
  let source = stimulus "duplicate-source" 1.0 in
  let duplicate = { source with arrived_at = 2.0 } in
  let state = State.with_pending (queue [ source; duplicate ]) State.empty in
  Alcotest.(check (list string))
    "first durable source owns the duplicate identity"
    [ "duplicate-source" ]
    (post_ids (State.pending state))
;;

let test_failure_without_ack_retains_source () =
  let state = State.with_pending (queue [ stimulus "retry-me" 1.0 ]) State.empty in
  ignore (select state);
  Alcotest.(check (list string))
    "failure or crash performs no queue mutation"
    [ "retry-me" ]
    (post_ids (State.pending state))
;;

let test_unrelated_enqueue_does_not_invalidate_exact_ack () =
  let source = stimulus "source" 1.0 in
  let state = State.with_pending (queue [ source ]) State.empty in
  let selected = select state in
  let changed =
    state
    |> State.with_revision 1L
    |> State.with_pending (queue [ source; stimulus "new-source" 2.0 ])
  in
  let acked =
    State.ack_pending ~selection:selected changed
    |> require_ok "unrelated enqueue must not invalidate exact source"
  in
  Alcotest.(check (list string))
    "only unrelated source remains"
    [ "new-source" ]
    (post_ids (State.pending acked))
;;

let test_reinserted_source_invalidates_old_selection () =
  let source = stimulus "source-aba" 1.0 in
  let initial = State.with_pending (queue [ source ]) State.empty in
  let old_selection = select initial in
  let reinserted =
    initial
    |> State.with_pending Queue.empty
    |> State.with_revision 1L
    |> State.with_pending (queue [ source ])
    |> State.with_revision 2L
  in
  let source_ref = State.source_snapshot_ref source in
  (match
     State.resolve_pending_selection
       ~source_ref
       ~source_incarnation:old_selection.admitted_revision
       reinserted
   with
   | Error _ -> ()
   | Ok _ ->
     Alcotest.fail "source ref bypassed the reinserted source incarnation");
  (match State.ack_pending ~selection:old_selection reinserted with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "old selection consumed a reinserted source");
  let current_selection = select reinserted in
  ignore
    (State.resolve_pending_selection
       ~source_ref
       ~source_incarnation:current_selection.admitted_revision
       reinserted
     |> require_ok "current source ref and incarnation");
  let acked =
    State.ack_pending ~selection:current_selection reinserted
    |> require_ok "current source incarnation ACK"
  in
  Alcotest.(check (list string))
    "current source incarnation is removable"
    []
    (post_ids (State.pending acked))
;;

let test_changed_selected_snapshot_fails_closed () =
  let source = stimulus "source" 1.0 in
  let state = State.with_pending (queue [ source ]) State.empty in
  let selected = select state in
  let changed_source = { source with arrived_at = 9.0 } in
  let changed = State.with_pending (queue [ changed_source ]) state in
  (match State.ack_pending ~selection:selected changed with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "changed selected snapshot was acknowledged");
  Alcotest.(check (list string))
    "changed source retained"
    [ "source" ]
    (post_ids (State.pending changed))
;;

let test_compact_terminal kind () =
  let channel = Keeper_continuation_channel.unrouted "compact terminal" in
  let source, receipt =
    match kind with
    | `Turn -> stimulus "completed" 1., State.Turn_completed
    | `Hitl ->
      let result : Queue.hitl_resolution =
        { approval_id = "one"; decision = Hitl_approved; channel }
      in
      { (stimulus "hitl-approval:one" 1.) with payload = Hitl_resolved result },
      State.Hitl_terminal result
  in
  let finish state source source_receipt id =
    let state = State.with_pending (queue [ source ]) state in
    let source_incarnation = (select state).admitted_revision in
    let operator_operation_id =
      match source_receipt with
      | State.Turn_completed ->
        Keeper_event_queue_operation_id.turn ~admitted_revision:source_incarnation
          ~source_ref:(State.source_snapshot_ref source)
      | Hitl_terminal _ -> id
    in
    let source_terminal : State.accepted_source_terminal =
      { source; source_incarnation; operator_operation_id; source_receipt }
    in
    match State.ack_pending_source_terminal ~applied_at:(source.arrived_at +. 0.5)
            ~source_terminal state |> require_ok "accept terminal" with
    | _, State.Transition_already_applied _ -> Alcotest.fail "unexpected terminal replay"
    | staged, State.Transition_applied row ->
      State.mark_transition_projected ~retain_previous:(fun _ -> true)
        ~transition_id:row.transition_id staged |> require_ok "project terminal"
  in
  let first = finish State.empty source receipt "original" in
  let state = finish first (stimulus "next" 2.) State.Turn_completed "next" in
  let json = State.to_yojson state |> Yojson.Safe.to_string |> Yojson.Safe.from_string in
  let restored = State.of_yojson json |> require_ok "valid compact terminal" in
  Alcotest.(check bool) "terminal witnesses round trip" true
    (State.projected_dispositions restored = State.projected_dispositions state);
  let replace name update = function
    | `Assoc fields ->
      `Assoc ((name, update (List.assoc name fields)) :: List.remove_assoc name fields)
    | _ -> Alcotest.fail "expected stored object"
  in
  let reject field value =
    let changed =
      replace "projected_dispositions" (function
        | `List [ row ] ->
          `List [ replace "witness" (replace field (fun _ -> value)) row ]
        | _ -> Alcotest.fail "expected one compact terminal") json
    in
    match State.of_yojson changed with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "compact terminal accepted changed %s" field
  in
  reject "source_ref" (`String (String.make 64 'b'));
  reject "source_incarnation" (`Int 1);
  reject "transition_ref" (`String (String.make 64 'a'));
  match kind with
  | `Turn ->
    let pending = stimulus "unrelated-pending" 3. in
    let snapshot = State.with_pending (queue [ pending ]) restored |> State.to_yojson in
    let old_snapshot =
      replace "projected_dispositions" (function
        | `List [ row ] ->
          `List
            [ replace "witness"
                (replace "source_kind" (fun _ -> `String "keeper_composition_completed")) row ]
        | _ -> Alcotest.fail "expected one compact terminal") snapshot
    in
    let reloaded = State.of_yojson old_snapshot |> require_ok "restore legacy composition witness" in
    Alcotest.(check bool) "the unrelated pending event survives" true
      ((select reloaded).source = pending);
    let open Yojson.Safe.Util in
    Alcotest.(check string) "the legacy witness keeps its wire value"
      "keeper_composition_completed"
      (State.to_yojson reloaded |> member "projected_dispositions" |> index 0
       |> member "witness" |> member "source_kind" |> to_string)
  | `Hitl ->
    reject "disposition" (`Assoc [ "kind", `String "turn_completed" ])
;;

let test_turn_completed_receipt_preserves_exact_source () =
  let source = stimulus "completed-turn-source-exact" 1.0 in
  let initial = State.with_pending (queue [ source ]) State.empty in
  let selection = select initial in
  let staged, receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:2.0
        ~selection
        initial
      |> require_ok "terminalize turn source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "first turn-completed terminalization was replayed"
  in
  Alcotest.(check (list string))
    "terminal source leaves runnable pending"
    []
    (post_ids (State.pending staged));
  (match State.transition_outbox staged with
   | [ { receipt = actual; stimuli = [ retained ] } ] ->
     Alcotest.(check string)
       "receipt identity is stable"
       receipt.transition_id
       actual.transition_id;
     Alcotest.(check bool)
       "exact source survives in the durable receipt"
       true
       (retained = source)
   | _ -> Alcotest.fail "turn-completed receipt did not retain one source");
  let projected =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:receipt.transition_id
      staged
    |> require_ok "project turn-completed receipt"
  in
  let later_source = stimulus "later-terminal-source" 2.5 in
  let with_later =
    projected
    |> State.with_revision (Int64.succ (State.revision projected))
    |> State.with_pending (queue [ later_source ])
  in
  let later_selection = select with_later in
  let later_staged, later_receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:2.75
        ~selection:later_selection
        with_later
      |> require_ok "terminalize later source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "later terminal source was replayed"
  in
  let projected =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:later_receipt.transition_id
      later_staged
    |> require_ok "displace turn-completed receipt into compact history"
  in
  (match
     State.projected_dispositions projected
     |> List.find_opt (function
       | State.Projected_witness witness ->
         String.equal witness.post_id source.post_id
       | State.Current_receipt _ -> false)
   with
   | Some (State.Projected_witness _) -> ()
   | Some (State.Current_receipt _) | None ->
     Alcotest.fail "turn-completed receipt did not become a compact witness");
  (match
     State.terminalize_pending_turn_completed
       ~applied_at:3.0
       ~selection
       projected
     |> require_ok "replay projected turn-completed receipt"
   with
   | replayed, State.Transition_already_applied actual ->
     Alcotest.(check string)
       "projected replay keeps operation identity"
       receipt.transition_id
       actual.transition_id;
     Alcotest.(check int64)
       "projected replay does not revise queue"
       (State.revision projected)
       (State.revision replayed)
   | _, State.Transition_applied _ ->
     Alcotest.fail "projected turn-completed receipt applied twice");
  let requeued =
    projected
    |> State.with_revision (Int64.succ (State.revision projected))
    |> State.with_pending (queue [ source ])
  in
  let next_selection = select requeued in
  (match
     State.terminalize_pending_turn_completed
       ~applied_at:4.0
       ~selection:next_selection
       requeued
     |> require_ok "terminalize re-enqueued identical source"
   with
   | next, State.Transition_applied next_receipt ->
     Alcotest.(check bool)
       "later selection receives a distinct operation"
       false
       (String.equal receipt.transition_id next_receipt.transition_id);
     Alcotest.(check (list string))
       "later identical source is removed"
       []
       (post_ids (State.pending next))
   | _, State.Transition_already_applied _ ->
     Alcotest.fail "later identical source was mistaken for the prior attempt");
  State.to_yojson projected
  |> State.of_yojson
  |> require_ok "turn-completed receipt round trip"
  |> ignore
;;

let test_turn_completed_receipt_is_terminal_and_replays () =
  let source = stimulus "completed-turn-source" 1.0 in
  let initial = State.with_pending (queue [ source ]) State.empty in
  let selection = select initial in
  let staged, receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:2.0
        ~selection
        initial
      |> require_ok "terminalize completed turn source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "first completed-turn terminalization was replayed"
  in
  Alcotest.(check (list string))
    "completed source leaves runnable pending"
    []
    (post_ids (State.pending staged));
  (match receipt.transition with
   | State.Ack_source_terminal { source_receipt = State.Turn_completed; _ } -> ()
   | State.Cancel_accepted _
   | State.Transfer_accepted _
   | State.Ack_source_terminal _ ->
     Alcotest.fail "completed turn did not commit Turn_completed evidence");
  let projected =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:receipt.transition_id
      staged
    |> require_ok "project completed turn receipt"
  in
  (match
     State.terminalize_pending_turn_completed
       ~applied_at:3.0
       ~selection
       projected
     |> require_ok "replay completed turn receipt"
   with
   | _, State.Transition_already_applied replayed ->
     Alcotest.(check string)
       "completion replay keeps transition identity"
       receipt.transition_id
       replayed.transition_id
   | _, State.Transition_applied _ ->
     Alcotest.fail "completed turn was applied twice")
;;

let schedule_stimulus occurrence_id arrived_at : Queue.stimulus =
  { post_id = occurrence_id
  ; urgency = Queue.Normal
  ; arrived_at
  ; payload =
      Queue.Schedule_due
        { occurrence_id
        ; schedule_instance_id = "schedule-instance"
        ; schedule_id = "schedule"
        ; due_at = arrived_at
        ; payload_digest = "schedule-digest"
        ; title = None
        ; message = "scheduled wake"
        ; result_delivery = None
        }
  }
;;

let occurrence_summary (occurrence : State.schedule_occurrence) =
  let evidence = function
    | State.Terminal_evidence_recorded -> "recorded"
    | State.Terminal_evidence_pending _ -> "pending-projection"
  in
  let source =
    match occurrence.occurrence_source with
    | State.Full_source _ -> "full"
    | State.Compact_source _ -> "compact"
  in
  let state =
    match occurrence.occurrence_state with
    | State.Occurrence_pending -> "pending"
    | State.Occurrence_transfer_projecting_to target -> "transfer-projecting:" ^ target
    | State.Occurrence_transferred_to target -> "transferred:" ^ target
    | State.Occurrence_completed e -> "completed:" ^ evidence e
    | State.Occurrence_cancelled (reason, e) -> "cancelled:" ^ reason ^ ":" ^ evidence e
  in
  String.concat "|" [ occurrence.occurrence_id; source; state ]
;;

let schedule_occurrence_summaries state =
  State.schedule_occurrences state |> List.map occurrence_summary
;;

(* The snapshot keeps a control character as a space. The decoder refuses a
   blank reason, a blank operation id and an id that two operations have, and
   then the Keeper cannot open its queue. *)
let test_a_cancellation_the_snapshot_would_refuse_is_not_accepted () =
  let source = stimulus "unreadable-cancellation" 1.0 in
  let initial = State.empty |> State.with_pending (queue [ source ]) in
  let readable : State.accepted_cancellation =
    { source
    ; source_incarnation =
        (select_ready
           ~now:(Unix.gettimeofday ())
           ~ready:(Queue.stimulus_identity_equal source)
           initial
         |> require_some "select cancellation source")
          .admitted_revision
    ; operator_operation_id = "cancel one"
    ; reason = "not needed"
    }
  in
  let cancel cancellation =
    State.cancel_pending_accepted ~applied_at:2.0 ~cancellation initial
  in
  let (_ : State.t * State.transition_result) =
    cancel readable |> require_ok "a readable cancellation"
  in
  List.iter
    (fun (cancellation : State.accepted_cancellation) ->
       match cancel cancellation with
       | Error (_ : string) -> ()
       | Ok _ -> Alcotest.fail "a cancellation the queue cannot read back was accepted")
    [ { readable with reason = "\001" }
    ; { readable with operator_operation_id = "\001" }
    ; { readable with operator_operation_id = "cancel\001one" }
    ]
;;

(* The schedule consumer decides whether an earlier occurrence was consumed
   only from [schedule_occurrences]. It must see every Schedule_due source
   across pending, outbox and projected history, and no other wake kind. *)
let test_schedule_occurrences_reports_only_schedule_sources () =
  let cancelled = schedule_stimulus "occurrence-cancelled" 1.0 in
  let other_kind = stimulus "occurrence-cancelled-bootstrap" 2.0 in
  let completed = schedule_stimulus "occurrence-completed" 3.0 in
  let initial =
    State.empty |> State.with_pending (queue [ cancelled; other_kind; completed ])
  in
  Alcotest.(check (list string))
    "pending schedule sources only"
    [ "occurrence-cancelled|full|pending"; "occurrence-completed|full|pending" ]
    (schedule_occurrence_summaries initial);
  let cancellation : State.accepted_cancellation =
    { source = cancelled
    ; source_incarnation =
        (select_ready
           ~now:(Unix.gettimeofday ())
           ~ready:(Queue.stimulus_identity_equal cancelled)
           initial
         |> require_some "select cancelled occurrence")
          .admitted_revision
    ; operator_operation_id = "supersede-occurrence"
    ; reason = "superseded"
    }
  in
  let staged_cancel, cancel_receipt =
    match
      State.cancel_pending_accepted ~applied_at:4.0 ~cancellation initial
      |> require_ok "stage cancellation"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "first cancellation was replayed"
  in
  Alcotest.(check (list string))
    "outbox cancellation awaits projection"
    [ "occurrence-completed|full|pending"
    ; "occurrence-cancelled|full|cancelled:superseded:pending-projection"
    ]
    (schedule_occurrence_summaries staged_cancel);
  let projected_cancel =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:cancel_receipt.transition_id
      staged_cancel
    |> require_ok "project cancellation"
  in
  Alcotest.(check (list string))
    "projected current receipt is recorded"
    [ "occurrence-completed|full|pending"
    ; "occurrence-cancelled|full|cancelled:superseded:recorded"
    ]
    (schedule_occurrence_summaries projected_cancel);
  let completed_selection =
    select_ready
      ~now:(Unix.gettimeofday ())
      ~ready:(Queue.stimulus_identity_equal completed)
      projected_cancel
    |> require_some "select completed occurrence"
  in
  let staged_complete, complete_receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:5.0
        ~selection:completed_selection
        projected_cancel
      |> require_ok "terminalize completed occurrence"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "completion was replayed"
  in
  let projected_complete =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:complete_receipt.transition_id
      staged_complete
    |> require_ok "project completion"
  in
  Alcotest.(check (list string))
    "displaced receipt becomes a compact witness; other kinds stay invisible"
    [ "occurrence-completed|full|completed:recorded"
    ; "occurrence-cancelled|compact|cancelled:projected cancellation:recorded"
    ]
    (schedule_occurrence_summaries projected_complete);
  Alcotest.(check (list string))
    "other wake kinds stay pending outside the schedule view"
    [ "occurrence-cancelled-bootstrap" ]
    (post_ids (State.pending projected_complete))
;;

let test_projected_disposition_ledger_replays_older_operation () =
  let large_payload_marker = "PROJECTED-PAYLOAD-MUST-NOT-SURVIVE-" in
  let cancelled_source : Queue.stimulus =
    { post_id = "cancelled-source"
    ; urgency = Queue.Normal
    ; arrived_at = 1.0
    ; payload =
        Queue.Schedule_due
          { occurrence_id = "cancelled-source"
          ; schedule_instance_id = "large-schedule-instance"
          ; schedule_id = "large-schedule"
          ; due_at = 1.0
          ; payload_digest = "large-schedule-digest"
          ; title = Some "large projected payload"
          ; message =
              String.concat "" (List.init 8_192 (fun _ -> large_payload_marker))
          ; result_delivery = None
          }
    }
  in
  let transferred_source = stimulus "transferred-source" 2.0 in
  let initial =
    State.empty
    |> State.with_pending (queue [ cancelled_source; transferred_source ])
  in
  let cancellation : State.accepted_cancellation =
    { source = cancelled_source
    ; source_incarnation =
        (select_ready
           ~now:(Unix.gettimeofday ())
           ~ready:(Queue.stimulus_identity_equal cancelled_source)
           initial
         |> require_some "select cancellation source")
          .admitted_revision
    ; operator_operation_id = "cancel-operation"
    ; reason = "operator cancelled"
    }
  in
  let staged_cancel, cancel_receipt =
    match
      State.cancel_pending_accepted
        ~applied_at:3.0
        ~cancellation
        initial
      |> require_ok "stage cancellation"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "first cancellation was replayed"
  in
  let projected_cancel =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:cancel_receipt.transition_id
      staged_cancel
    |> require_ok "project cancellation"
  in
  let transfer : State.accepted_transfer =
    { source = transferred_source
    ; source_incarnation =
        (select_ready
           ~now:(Unix.gettimeofday ())
           ~ready:(Queue.stimulus_identity_equal transferred_source)
           projected_cancel
         |> require_some "select transfer source")
          .admitted_revision
    ; operator_operation_id = "transfer-operation"
    ; from_keeper = "source-keeper"
    ; to_keeper = "target-keeper"
    ; target_trace_id = Keeper_id.For_testing.unsafe_trace_id_of_string "target-trace"
    }
  in
  let staged_transfer, transfer_receipt =
    match
      State.transfer_pending_accepted
        ~applied_at:4.0
        ~transfer
        projected_cancel
      |> require_ok "stage transfer"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "first transfer was replayed"
  in
  let projected_transfer =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:transfer_receipt.transition_id
      staged_transfer
    |> require_ok "project transfer"
  in
  Alcotest.(check int)
    "both disposition witnesses survive"
    2
    (List.length (State.projected_dispositions projected_transfer));
  let projected_json =
    State.to_yojson projected_transfer |> Yojson.Safe.to_string
  in
  Alcotest.(check bool)
    "older projected payload bytes are absent from the compact witness"
    false
    (Astring.String.is_infix ~affix:large_payload_marker projected_json);
  Alcotest.(check bool)
    "compact history size is independent of the projected payload bytes"
    true
    (String.length projected_json < 32_768);
  let malformed_witness_json =
    match Yojson.Safe.from_string projected_json with
    | `Assoc state_fields ->
      let projected =
        match List.assoc "projected_dispositions" state_fields with
        | `List [ `Assoc storage_fields ] ->
          let malformed =
            match List.assoc "witness" storage_fields with
            | `Assoc witness_fields ->
              `Assoc
                (("transition_ref", `String "not-a-sha256")
                 :: List.remove_assoc "transition_ref" witness_fields)
            | _ -> Alcotest.fail "compact witness must be an object"
          in
          `List
            [ `Assoc
                (("witness", malformed)
                 :: List.remove_assoc "witness" storage_fields)
            ]
        | _ -> Alcotest.fail "expected one compact projected witness"
      in
      `Assoc
        (("projected_dispositions", projected)
         :: List.remove_assoc "projected_dispositions" state_fields)
    | _ -> Alcotest.fail "event queue state must be an object"
  in
  (match State.of_yojson malformed_witness_json with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "malformed compact witness was accepted");
  let reloaded =
    Yojson.Safe.from_string projected_json
    |> State.of_yojson
    |> require_ok "reload projected disposition ledger"
  in
  (match
     State.prior_disposition_by_operation_id
       cancellation.operator_operation_id
       reloaded
   with
   | Some (State.Current_receipt receipt) ->
     Alcotest.(check string)
       "older operation is directly recoverable by durable operation identity"
       cancel_receipt.transition_id
       receipt.transition_id
   | Some (State.Projected_witness witness) ->
     Alcotest.(check string)
       "older compact witness is directly recoverable by durable operation identity"
       cancel_receipt.transition_id
       witness.transition_id
   | None ->
     Alcotest.fail "older operation disappeared from durable disposition lookup");
  (match
     State.cancel_pending_accepted
       ~applied_at:5.0
       ~cancellation
       reloaded
     |> require_ok "replay older cancellation"
   with
   | replayed, State.Transition_already_applied receipt ->
     Alcotest.(check string)
       "older operation keeps its transition identity"
       cancel_receipt.transition_id
       receipt.transition_id;
     Alcotest.(check int64)
       "older operation replay does not revise"
       (State.revision reloaded)
       (State.revision replayed)
   | _, State.Transition_applied _ ->
     Alcotest.fail "older cancellation was applied twice");
  (* The wire format permits a compact ledger with an empty full
     slot. Lookup must still reserve its operation ids across reload. *)
  let no_last =
    match Yojson.Safe.from_string projected_json with
    | `Assoc fields ->
      State.of_yojson (`Assoc (("last_transition", `Null) :: List.remove_assoc "last_transition" fields))
      |> require_ok "reload compact history without a full slot"
    | _ -> Alcotest.fail "queue state must be an object"
  in
  (match State.cancel_pending_accepted ~applied_at:5.0 ~cancellation no_last
         |> require_ok "retry from compact history only" with
   | replayed, State.Transition_already_applied receipt ->
     Alcotest.(check string) "same transition" cancel_receipt.transition_id receipt.transition_id;
     Alcotest.(check int64) "retry did not revise" (State.revision no_last) (State.revision replayed)
   | _, State.Transition_applied _ -> Alcotest.fail "compact entry disappeared with the full slot");
  let conflicting = { cancellation with reason = "changed replay reason" } in
  (match
     State.cancel_pending_accepted
       ~applied_at:6.0
       ~cancellation:conflicting
       reloaded
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "compact witness accepted a changed transition payload")
;;

(* A Board source with its audience encodes to exactly these bytes. The
   cancellation and transfer receipts name a source by the hash of its bytes, so
   a change in field order or spelling would stop a receipt from matching the
   source it was written for. *)
let test_board_source_keeps_its_wire_bytes_and_fingerprint () =
  let comment_id = "c-" ^ String.make 32 'a' in
  List.iter
    (fun (label, source_bytes, fingerprint) ->
       let source =
         Yojson.Safe.from_string source_bytes
         |> Queue.stimulus_of_yojson
         |> require_ok ("decode " ^ label)
       in
       Alcotest.(check string)
         (label ^ " keeps its canonical wire bytes")
         source_bytes
         (Queue.stimulus_to_yojson source |> Yojson.Safe.to_string);
       Alcotest.(check string)
         (label ^ " keeps its fingerprint")
         fingerprint
         (State.source_snapshot_ref source))
    [ ( "post with a discoverable audience"
      , {|{"post_id":"pinned-post","urgency":"normal","arrived_at_unix":1.0,"payload":{"kind":"board_signal","board_kind":"post_created","author":"alice","title":"title","content":"body","hearth":null,"updated_at_unix":null,"audience":{"kind":"discoverable"}}}|}
      , "6847cfec43d5d725d59c8d02dae2e9d765d0c4a3d9d7b687b7cc5cdf1ac9591e" )
    ; ( "comment with targeted audience"
      , {|{"post_id":"pinned-comment","urgency":"normal","arrived_at_unix":2.0,"payload":{"kind":"board_signal","board_kind":"comment_added","author":"bob","title":"title","content":"reply","hearth":null,"updated_at_unix":null,"audience":{"kind":"targets","targets":["alpha"]},"comment_id":"|}
        ^ comment_id
        ^ {|","parent_id":null}}|}
      , "2baa74164bec00281638fd57bc7250d302129a18acaeb3a0473bc37de3bf60db" )
    ]
;;

let entry_named state post_id =
  State.pending_selections state
  |> List.find (fun (entry : State.pending_selection) ->
    String.equal entry.source.post_id post_id)
;;

let test_arrival_follows_the_entry_through_edits () =
  let state =
    State.with_pending (queue [ stimulus "first" 1.0; stimulus "second" 2.0 ]) State.empty
  in
  Alcotest.(check (list int64))
    "each admitted entry takes the next number"
    [ 0L; 1L ]
    (List.map (fun (entry : State.pending_selection) -> entry.arrival)
       (State.pending_selections state));
  let seen = select state in
  let reprioritized, _ =
    State.reprioritize_pending ~selection:seen ~urgency:Queue.Low state
    |> require_ok "reprioritize"
  in
  let deferred, _ =
    State.defer_pending_batch ~selections:[ seen ] state |> require_ok "defer"
  in
  List.iter
    (fun (label, edited) ->
       let after = entry_named edited "first" in
       Alcotest.(check bool) (label ^ " keeps the same entry") true
         (State.same_entry seen after);
       Alcotest.(check int64) (label ^ " keeps its arrival number") seen.arrival
         after.arrival;
       Alcotest.(check bool) (label ^ " changes the selection fence") true
         (Int64.compare after.admitted_revision seen.admitted_revision > 0))
    [ "reprioritize", reprioritized; "defer", deferred ];
  let later =
    State.with_pending
      (queue [ stimulus "first" 1.0; stimulus "second" 2.0; stimulus "third" 3.0 ])
      state
  in
  Alcotest.(check int64) "a source admitted later takes the next number" 2L
    (entry_named later "third").arrival;
  Alcotest.(check int64) "the earlier sources keep their numbers" 0L
    (entry_named later "first").arrival;
  let acked = State.ack_pending ~selection:seen state |> require_ok "ack" in
  let reinserted =
    State.with_pending (queue [ stimulus "first" 1.0; stimulus "second" 2.0 ]) acked
  in
  let again = entry_named reinserted "first" in
  Alcotest.(check bool) "ACK then reinsertion is another entry" false
    (State.same_entry seen again);
  Alcotest.(check bool) "and it takes a later number" true
    (Int64.compare again.arrival seen.arrival > 0)
;;

let test_arrival_counter_must_cover_every_entry () =
  let state =
    State.with_pending (queue [ stimulus "a" 1.0; stimulus "b" 2.0 ]) State.empty
  in
  let json = State.to_yojson state in
  let replace_top name value =
    match json with
    | `Assoc fields ->
      `Assoc (List.map (fun (key, v) -> if String.equal key name then key, value else key, v) fields)
    | _ -> Alcotest.fail "state codec did not emit an object"
  in
  ignore (State.of_yojson (replace_top "next_arrival" (`Intlit "2"))
          |> require_ok "counter just above the highest entry");
  (match State.of_yojson (replace_top "next_arrival" (`Intlit "1")) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "counter at an entry's number was accepted");
  let both_numbered_zero =
    match json with
    | `Assoc fields ->
      `Assoc
        (List.map
           (function
             | "pending", `List entries ->
               ( "pending"
               , `List
                   (List.map
                      (function
                        | `Assoc entry ->
                          `Assoc
                            (List.map
                               (fun (key, v) ->
                                  if String.equal key "arrival" then key, `Intlit "0" else key, v)
                               entry)
                        | other -> other)
                      entries) )
             | field -> field)
           fields)
    | _ -> Alcotest.fail "state codec did not emit an object"
  in
  match State.of_yojson both_numbered_zero with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "two entries with one arrival number were accepted"
;;

let test_current_schema_round_trip () =
  let state = State.with_pending (queue [ stimulus "fresh" 1.0 ]) State.empty in
  let json = State.to_yojson state in
  let decoded = State.of_yojson json |> require_ok "current schema round trip" in
  (match json with
   | `Assoc fields ->
     Alcotest.(check (list string))
       "pending-only durable fields"
       [ "accepted_transfer_projections"
       ; "last_transition"
       ; "next_arrival"
       ; "pending"
       ; "projected_dispositions"
       ; "revision"
       ; "schema"
       ; "transition_outbox"
       ]
       (List.map fst fields |> List.sort String.compare)
   | _ -> Alcotest.fail "state codec did not emit an object");
  Alcotest.(check (list string))
    "fresh pending survives"
    [ "fresh" ]
    (post_ids (State.pending decoded));
  let duplicated_pending =
    match json with
    | `Assoc fields ->
      `Assoc
        (List.map
           (function
             | "pending", `List [ entry ] ->
               "pending", `List [ entry; entry ]
             | field -> field)
           fields)
    | _ -> Alcotest.fail "state codec did not emit an object"
  in
  (match State.of_yojson duplicated_pending with
   | Error _ -> ()
   | Ok _ ->
     Alcotest.fail "duplicate pending source identity was accepted")
;;

(* The snapshot is rewritten whole rather than appended to, so an unchanged
   file is the same bytes and the decoded state can stand. Re-reading it was
   282 MB of allocation every thirty seconds on an idle fleet, done holding
   the owner's lock (measured 2026-09-05). *)
let test_unchanged_snapshot_is_not_reparsed () =
  with_temp_dir "queue_snapshot_cache_" (fun base_path ->
    let keeper_name = "cached" in
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending (stimulus "p-1" 1.0))
    |> require_ok "seed the queue";
    let read () =
      Persistence.load_state_result ~base_path ~keeper_name |> require_ok "load"
    in
    let first = read () in
    let hits_after_first = Persistence.For_testing.snapshot_cache_hits () in
    let second = read () in
    Alcotest.(check bool)
      "the second read is a hit"
      true
      (Persistence.For_testing.snapshot_cache_hits () > hits_after_first);
    Alcotest.(check bool)
      "and it is the same state"
      true
      (post_ids (State.pending first) = post_ids (State.pending second));
    (* A write moves the file, and the state that comes back after it is the
       written one -- not the one the cache was holding. *)
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      Queue.enqueue pending (stimulus "p-2" 2.0))
    |> require_ok "write again";
    let reads_before = Persistence.For_testing.snapshot_cache_reads () in
    let hits_before = Persistence.For_testing.snapshot_cache_hits () in
    let third = read () in
    Alcotest.(check bool)
      "a write is visible through the cache"
      true
      (post_ids (State.pending third) <> post_ids (State.pending second));
    (* A write has no read-bound file identity. The first read decodes it,
       and subsequent unchanged reads may reuse that observed snapshot. *)
    Alcotest.(check int)
      "the first read after a write decodes"
      hits_before
      (Persistence.For_testing.snapshot_cache_hits ());
    Alcotest.(check int)
      "and it was one read"
      (reads_before + 1)
      (Persistence.For_testing.snapshot_cache_reads ());
    let fourth = read () in
    Alcotest.(check int) "the next unchanged read hits"
      (hits_before + 1) (Persistence.For_testing.snapshot_cache_hits ());
    Alcotest.(check (list string)) "cached state matches the decoded write"
      (post_ids (State.pending third)) (post_ids (State.pending fourth)))
;;

let suites =
  [ ( "state"
    , [ Alcotest.test_case "peek keeps pending authoritative" `Quick test_peek_keeps_pending_authoritative
      ; Alcotest.test_case
            "schedule occurrences report only schedule sources"
            `Quick
            test_schedule_occurrences_reports_only_schedule_sources
      ; Alcotest.test_case
            "a cancellation the snapshot would refuse is not accepted"
            `Quick
            test_a_cancellation_the_snapshot_would_refuse_is_not_accepted
      ; Alcotest.test_case "exact ack preserves distinct source" `Quick test_exact_ack_removes_only_selected_identity
      ; Alcotest.test_case "an unchanged snapshot is not reparsed" `Quick
            test_unchanged_snapshot_is_not_reparsed
      ; Alcotest.test_case
            "fresh state prefers Normal before Low"
            `Quick
            test_fresh_state_prefers_normal_before_low
      ; Alcotest.test_case
            "Normal completion alternates to Low without aging wait"
            `Quick
            test_normal_ack_alternates_to_low_without_aging_wait
      ; Alcotest.test_case
            "Low alternation never preempts Immediate"
            `Quick
            test_low_alternation_never_preempts_immediate
      ; Alcotest.test_case
            "multiple Low entries keep FIFO and defer order"
            `Quick
            test_multiple_low_entries_keep_fifo_and_defer_order
      ; Alcotest.test_case
            "pending collapses duplicate source identity"
            `Quick
            test_pending_collapses_duplicate_source_identity
      ; Alcotest.test_case "failure retains source" `Quick test_failure_without_ack_retains_source
      ; Alcotest.test_case
            "unrelated enqueue survives exact ack"
            `Quick
            test_unrelated_enqueue_does_not_invalidate_exact_ack
      ; Alcotest.test_case
            "reinserted source rejects old selection"
            `Quick
            test_reinserted_source_invalidates_old_selection
      ; Alcotest.test_case
            "changed selected snapshot fails closed"
            `Quick
            test_changed_selected_snapshot_fails_closed
      ; Alcotest.test_case "compact completed turn" `Quick (test_compact_terminal `Turn)
      ; Alcotest.test_case "compact HITL resolution" `Quick (test_compact_terminal `Hitl)
      ; Alcotest.test_case
            "turn completed receipt preserves exact source"
            `Quick
            test_turn_completed_receipt_preserves_exact_source
      ; Alcotest.test_case
            "turn completion is terminal and replays"
            `Quick
            test_turn_completed_receipt_is_terminal_and_replays
      ; Alcotest.test_case
            "older projected disposition replays"
            `Quick
            test_projected_disposition_ledger_replays_older_operation
      ; Alcotest.test_case
            "Board source keeps its wire bytes and fingerprint"
            `Quick
            test_board_source_keeps_its_wire_bytes_and_fingerprint
      ; Alcotest.test_case
            "current schema only"
            `Quick
            test_current_schema_round_trip
      ; Alcotest.test_case
            "arrival follows the entry through edits"
            `Quick
            test_arrival_follows_the_entry_through_edits
      ; Alcotest.test_case
            "arrival counter covers every entry"
            `Quick
            test_arrival_counter_must_cover_every_entry
      ] )
  ]
