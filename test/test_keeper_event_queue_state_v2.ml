module Queue = Keeper_event_queue
module State = Keeper_event_queue_state
module Persistence = Keeper_event_queue_persistence
module Keeper_reaction_ledger = Masc.Keeper_reaction_ledger
module Registry_event_queue = Masc.Keeper_registry_event_queue

(* The production peek, read back as the exact pending selection. *)
let select_ready ~now ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~now ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~now ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~now ~ready)
;;

(* Prompts moved from code into config/prompts; load them so keeper world event
   rows render a non-empty title and preview. Matches the other
   prompt-rendering tests. *)
let () =
  let prompt_dir =
    Filename.concat
      (match Sys.getenv_opt "DUNE_SOURCEROOT" with
       | Some root -> root
       | None -> Sys.getcwd ())
      "config/prompts"
  in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir

let require_ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let require_some label = function
  | Some value -> value
  | None -> Alcotest.failf "%s: expected Some" label
;;

let stimulus post_id arrived_at : Queue.stimulus =
  { post_id; urgency = Queue.Normal; arrived_at; payload = Queue.Bootstrap }
;;

let queue stimuli = List.fold_left Queue.enqueue Queue.empty stimuli

let post_ids queue =
  Queue.to_list queue |> List.map (fun (item : Queue.stimulus) -> item.post_id)
;;

let select ?(now = Unix.gettimeofday ()) state =
  select_ready ~now ~ready:(fun _ -> true) state
  |> require_some "pending selection"
;;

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

(* Retention updates the exact durable selection. Its count is observation
   and source-binding metadata, never authority to acknowledge a request. *)
let test_checkpoint_retention_spends_the_caller_snapshot () =
  let state = State.with_pending (queue [ stimulus "discord-a" 1.0 ]) State.empty in
  let selected = select state in
  let bumped, (updated, retentions) =
    State.note_checkpoint_retention ~selection:selected state
    |> require_ok "note retention"
  in
  Alcotest.(check int) "count is one" 1 retentions;
  Alcotest.(check int) "entry carries the count" 1
    (List.hd (State.pending_selections bumped)).checkpoint_retentions;
  (match State.validate_pending_selection ~selection:selected bumped with
   | Error _ -> () (* the pre-bump snapshot is structurally spent *)
   | Ok () -> Alcotest.fail "pre-bump snapshot still validates");
  let acked =
    State.ack_pending ~selection:updated bumped |> require_ok "ack updated"
  in
  Alcotest.(check (list string)) "ack with updated selection" []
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
  | `Turn -> ()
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

(* #38527: retirement is the moment an un-re-askable receipt is dropped. A
   completion nobody can re-ask never enters the list, the newest receipt
   stays answerable through last_transition (its replay resolves without the
   list), and a second retirement without an asker still leaves the list
   empty. *)
let test_projected_dispositions_do_not_accumulate_without_an_asker () =
  let source = stimulus "unasked-turn-source" 1.0 in
  let initial = State.with_pending (queue [ source ]) State.empty in
  let staged, receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:2.0
        ~selection:(select initial)
        initial
      |> require_ok "terminalize first unasked source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "first unasked terminalization was replayed"
  in
  let projected =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> false)
      ~transition_id:receipt.transition_id
      staged
    |> require_ok "project first unasked receipt"
  in
  Alcotest.(check int)
    "no asker means no retained witness"
    0
    (List.length
       (List.filter
          (function State.Projected_witness _ -> true | _ -> false)
          (State.projected_dispositions projected)));
  (match
     State.terminalize_pending_turn_completed
       ~applied_at:3.0
       ~selection:(select initial)
       projected
     |> require_ok "replay unasked completion"
   with
   | _, State.Transition_already_applied replayed ->
     Alcotest.(check string)
       "replay resolves through last_transition without a retained witness"
       receipt.transition_id
       replayed.transition_id
   | _, State.Transition_applied _ ->
     Alcotest.fail "unasked completion was applied twice");
  let later_source = stimulus "unasked-later-source" 3.5 in
  let with_later =
    projected
    |> State.with_revision (Int64.succ (State.revision projected))
    |> State.with_pending (queue [ later_source ])
  in
  let later_staged, later_receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:3.75
        ~selection:(select with_later)
        with_later
      |> require_ok "terminalize second unasked source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "second unasked terminalization was replayed"
  in
  let projected_twice =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> false)
      ~transition_id:later_receipt.transition_id
      later_staged
    |> require_ok "project second unasked receipt"
  in
  Alcotest.(check int)
    "a second retirement without an asker still keeps the list empty"
    0
    (List.length
       (List.filter
          (function State.Projected_witness _ -> true | _ -> false)
          (State.projected_dispositions projected_twice)));
  (match
     List.filter
       (function State.Current_receipt _ -> true | _ -> false)
       (State.projected_dispositions projected_twice)
   with
   | [ State.Current_receipt newest ] ->
     Alcotest.(check string)
       "the newest receipt is the second completion"
       later_receipt.transition_id
       newest.transition_id
   | _ ->
     Alcotest.fail
       "projected dispositions must hold exactly the newest receipt");
  State.to_yojson projected_twice
  |> State.of_yojson
  |> require_ok "retention state round trip"
  |> ignore
;;

(* #38527: a receipt a standing asker can re-ask stays. Two completions with
   the first retained hold exactly one witness -- the first receipt, because
   the newest always lives in last_transition instead. *)
let test_projected_dispositions_keep_receipts_with_an_asker () =
  let source = stimulus "asked-turn-source" 1.0 in
  let initial = State.with_pending (queue [ source ]) State.empty in
  let staged, receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:2.0
        ~selection:(select initial)
        initial
      |> require_ok "terminalize asked source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "asked terminalization was replayed"
  in
  let projected =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:receipt.transition_id
      staged
    |> require_ok "project asked receipt"
  in
  let later_source = stimulus "asked-later-source" 3.0 in
  let with_later =
    projected
    |> State.with_revision (Int64.succ (State.revision projected))
    |> State.with_pending (queue [ later_source ])
  in
  let later_staged, later_receipt =
    match
      State.terminalize_pending_turn_completed
        ~applied_at:3.25
        ~selection:(select with_later)
        with_later
      |> require_ok "terminalize later asked source"
    with
    | state, State.Transition_applied receipt -> state, receipt
    | _, State.Transition_already_applied _ ->
      Alcotest.fail "later asked terminalization was replayed"
  in
  let projected_twice =
    State.mark_transition_projected
      ~retain_previous:(fun _ -> true)
      ~transition_id:later_receipt.transition_id
      later_staged
    |> require_ok "project later asked receipt"
  in
  (match
     List.filter
       (function State.Projected_witness _ -> true | _ -> false)
       (State.projected_dispositions projected_twice)
   with
   | [ State.Projected_witness witness ] ->
     Alcotest.(check string)
       "the retained witness is the first receipt"
       receipt.transition_id
       witness.transition_id
   | _ ->
     Alcotest.fail
       "two completions with one asker must hold exactly one witness")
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

let with_temp_dir prefix f =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote path)))
    (fun () -> f path)
;;

let with_state_change_observer observer f =
  Persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> observer ());
  Fun.protect
    ~finally:(fun () -> Persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ()))
    f
;;

(* A snapshot write is a rename, so a rewrite of even the same bytes is a new
   inode with a new ctime. *)
let same_file_identity (before : Unix.stats) (after : Unix.stats) =
  before.st_dev = after.st_dev
  && before.st_ino = after.st_ino
  && Float.equal before.st_ctime after.st_ctime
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

let test_transition_wal_commit_observer_exactly_once () =
  with_temp_dir "keeper-event-queue-observer-wal" (fun base_path ->
    let keeper_name = "wal-observer-keeper" in
    let source = stimulus "wal-observer-source" 1.0 in
    Persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ());
    Persistence.enqueue_stimulus_if_absent_result
      ~base_path
      ~keeper_name
      source
    |> require_ok "seed WAL observer source"
    |> ignore;
    let selection =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "select WAL observer source"
      |> require_some "WAL observer selection"
    in
    let notifications = ref 0 in
    with_state_change_observer
      (fun () -> incr notifications)
      (fun () ->
         let first =
           Persistence.terminalize_pending_turn_completed_result
             ~base_path
             ~keeper_name
             ~applied_at:2.0
             ~selection
             ()
           |> require_ok "commit observed transition WAL"
         in
         (match first with
          | Persistence.Turn_terminal_committed (Persistence.Transition_applied _) -> ()
          | Persistence.Turn_terminal_committed
              ( Persistence.Transition_already_applied _
              | Persistence.Transition_committed_followup_failed _ ) ->
            Alcotest.fail "first terminal transition did not apply cleanly"
          | Persistence.Turn_selection_withdrawn ->
            Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
         Alcotest.(check int) "WAL commit notifies once" 1 !notifications;
         let replay =
           Persistence.terminalize_pending_turn_completed_result
             ~base_path
             ~keeper_name
             ~applied_at:3.0
             ~selection
             ()
           |> require_ok "replay observed transition WAL"
         in
         (match replay with
          | Persistence.Turn_terminal_committed (Persistence.Transition_already_applied _) -> ()
          | Persistence.Turn_terminal_committed
              ( Persistence.Transition_applied _
              | Persistence.Transition_committed_followup_failed _ ) ->
            Alcotest.fail "transition WAL replay committed again"
          | Persistence.Turn_selection_withdrawn ->
            Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
         Alcotest.(check int) "WAL replay does not notify" 1 !notifications))
;;

let test_primary_replacement_cannot_poison_cache () =
  with_temp_dir "keeper-primary-cache-replacement" (fun base_path ->
    let keeper_name = "cache-replacement" in
    Persistence.update_result ~base_path ~keeper_name (fun q ->
      Queue.enqueue q (stimulus "original" 1.0)) |> require_ok "seed snapshot";
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat dir Persistence.snapshot_filename in
    let replacement = Filename.concat dir "replacement" in
    let bytes = {|{"schema":"unsupported-replacement","pending":["retain"]}|} in
    Out_channel.with_open_bin replacement (fun oc -> output_string oc bytes);
    let interleaved = ref false in
    let result = Persistence.For_testing.load_state_with_read_interleave
      ~base_path ~keeper_name
      ~after_read:(fun () -> interleaved := true; Unix.rename replacement primary) in
    Alcotest.(check bool) "replacement occurred after decode" true !interleaved;
    (match result with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "replacement was cached as original state");
    (match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
       (stimulus "new" 2.0) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "cache bypass overwrote replacement evidence");
    Alcotest.(check string) "replacement bytes retained" bytes
      (In_channel.with_open_bin primary In_channel.input_all))
;;

let test_dangling_primary_is_not_absence () =
  with_temp_dir "keeper-primary-dangling" (fun base_path ->
    let keeper_name = "dangling-primary" in
    Persistence.update_result ~base_path ~keeper_name (fun q ->
      Queue.enqueue q (stimulus "retained" 1.0)) |> require_ok "seed primary";
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat dir Persistence.snapshot_filename in
    Unix.unlink primary;
    let missing_target = Filename.concat dir "missing-target" in
    Unix.symlink missing_target primary;
    (match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
       (stimulus "replacement" 2.0) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "dangling primary link treated as first boot");
    Alcotest.(check string) "primary link retained" missing_target (Unix.readlink primary);
    Alcotest.(check bool) "missing target not created" false (Sys.file_exists missing_target);
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error (Persistence.State_failed (Persistence.File_rejected failure)) ->
       Alcotest.(check bool) "indirect entry is a deliberate content policy" true
         (failure.cause = Persistence.Invalid_entry
          && Persistence.recovery_decision (State_failed (File_rejected failure)) = Start_quarantine)
     | _ -> Alcotest.fail "indirect entry lost its classified rejection");
    let moved = Persistence.move_aside_undecodable_result ~base_path ~keeper_name
      ~rejected_path_of:(fun path -> path ^ ".rejected-indirect")
      |> require_ok "explicit indirect-entry quarantine" in
    Alcotest.(check string) "entry moved without following its target" missing_target
      (Unix.readlink moved.rejected_path))
;;

let test_classified_failures_preserve_quarantine_policy () =
  let snapshot_bytes = State.to_yojson State.empty |> Yojson.Safe.to_string in
  let cases =
    [ "snapshot-json", Persistence.Snapshot, "{", Persistence.Invalid_json
    ; "snapshot-schema", Persistence.Snapshot, "{}", Persistence.Invalid_content
    ; "snapshot-domain", Persistence.Snapshot,
        Yojson.Safe.to_string (`Assoc ["schema", `String Keeper_event_queue_schema.state]),
        Persistence.Invalid_content
    ; "wal-json", Persistence.Transition_wal, "{\n", Persistence.Invalid_json
    ; "wal-domain", Persistence.Transition_wal, "{}\n", Persistence.Invalid_content
    ; "wal-tail", Persistence.Transition_wal, "{", Persistence.Incomplete_wal_tail
    ] in
  List.iter (fun (keeper_name, file, bytes, cause) ->
    with_temp_dir "keeper-queue-classified" (fun base_path ->
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      Fs_compat.mkdir_p dir;
      let snapshot = Filename.concat dir Persistence.snapshot_filename in
      let wal = Filename.concat dir Persistence.transition_wal_filename in
      let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
      write snapshot snapshot_bytes;
      let path = match file with
        | Persistence.Snapshot -> snapshot
        | Transition_wal -> wal
        | Quarantine_intent -> Alcotest.fail "not a content fixture" in
      write path bytes;
      let failure = match Persistence.validate_existing_state_read_only_classified_result
        ~base_path ~keeper_name with
        | Error (Persistence.State_failed (Persistence.File_rejected failure)) -> failure
        | Error failure -> Alcotest.fail (Persistence.read_only_failure_to_string failure)
        | Ok _ -> Alcotest.fail "invalid durable bytes were accepted" in
      Alcotest.(check bool) "original cause retained" true (failure.cause = cause);
      Alcotest.(check string) "actual failed path retained" path failure.path;
      Alcotest.(check bool) "content permits explicit quarantine" true
        (Persistence.recovery_decision (State_failed (File_rejected failure)) = Start_quarantine);
      Alcotest.(check string) "validation does not truncate or replace bytes" bytes
        (In_channel.with_open_bin path In_channel.input_all);
      let cleanup : Fs_compat.private_jsonl_operation_failure =
        { operation = Close_transaction_data
        ; exception_ = Unix.Unix_error (Unix.EIO, "close", path)
        ; backtrace = Printexc.get_callstack 0 } in
      Alcotest.(check bool) "independent cleanup failure refuses recovery" true
        (Persistence.recovery_decision (State_failed (File_rejected
           { failure with cleanup_failure = Some cleanup })) = Refuse_recovery);
      List.iter (fun operational_cause ->
        Alcotest.(check bool) "operational cause refuses recovery" true
          (Persistence.recovery_decision (State_failed (File_rejected
             { failure with cause = operational_cause })) = Refuse_recovery))
        [Persistence.Io_failure; Inspection_failure; Coherence_failure; Quarantine_incomplete];
      let moved = Persistence.move_aside_undecodable_result ~base_path ~keeper_name
        ~rejected_path_of:(fun path -> path ^ ".rejected-classified")
        |> require_ok "explicit content quarantine" in
      Alcotest.(check string) "locked re-read names original failed path" path moved.path;
      Alcotest.(check string) "rejected bytes retained exactly" bytes
        (In_channel.with_open_bin moved.rejected_path In_channel.input_all))) cases
;;

let test_classified_absence_intent_and_inspection_are_distinct () =
  with_temp_dir "keeper-queue-operational" (fun base_path ->
    let keeper_name = "operational" in
    Persistence.load_state_result ~base_path ~keeper_name
    |> require_ok "ordinary absent queue remains empty" |> fun state ->
    Alcotest.(check bool) "missing queue is empty" true (Queue.is_empty (State.pending state));
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error ((Persistence.State_failed (Persistence.State_missing _)) as failure) ->
       Alcotest.(check bool) "missing durable state refuses recovery" true
         (Persistence.recovery_decision failure = Refuse_recovery)
     | _ -> Alcotest.fail "required absence lost its constructor");
    (match Persistence.validate_existing_state_read_only_classified_result
       ~base_path ~keeper_name:"invalid/keeper" with
     | Error ((Persistence.Owner_unresolved _) as failure) ->
       Alcotest.(check bool) "unresolved owner refuses recovery" true
         (Persistence.recovery_decision failure = Refuse_recovery)
     | _ -> Alcotest.fail "invalid owner lost its constructor");
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let intent = Filename.concat dir "event-queue-quarantine-v1.json" in
    let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
    write intent "{";
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error (Persistence.State_failed (Persistence.File_rejected failure)) ->
       Alcotest.(check bool) "observed intent has its own cause" true
         (failure.file = Persistence.Quarantine_intent && failure.cause = Persistence.Quarantine_incomplete);
       Alcotest.(check bool) "observed intent permits only explicit validated resume" true
         (Persistence.recovery_decision (State_failed (File_rejected failure)) = Resume_quarantine);
       let cleanup : Fs_compat.private_jsonl_operation_failure =
         { operation = Close_transaction_data
         ; exception_ = Unix.Unix_error (Unix.EIO, "close", intent)
         ; backtrace = Printexc.get_callstack 0 } in
       Alcotest.(check bool) "cleanup failure forbids even journal resume" true
         (Persistence.recovery_decision (State_failed (File_rejected
            { failure with cleanup_failure = Some cleanup })) = Refuse_recovery)
     | _ -> Alcotest.fail "present malformed intent was not retained");
    (match Persistence.move_aside_undecodable_result ~base_path ~keeper_name
       ~rejected_path_of:(fun path -> path ^ ".rejected-inspection") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "malformed journal was replaced");
    Alcotest.(check string) "journal bytes retained" "{" (In_channel.with_open_bin intent In_channel.input_all);
    Unix.unlink intent;
    Unix.rmdir dir;
    Unix.symlink (Filename.basename dir) dir;
    (* This produces real ELOOP even for privileged users. The failing object
       is journal inspection through an ancestor, not invalid JSON. *)
    (match Unix.lstat intent with
     | exception Unix.Unix_error (Unix.ELOOP, _, _) -> ()
     | _ -> Alcotest.fail "fixture did not produce actual ELOOP");
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error (Persistence.State_failed (Persistence.File_rejected failure)) ->
       Alcotest.(check bool) "inspection failure is not a present intent" true
         (failure.file = Persistence.Quarantine_intent && failure.cause = Persistence.Inspection_failure);
       Alcotest.(check bool) "inspection refuses recovery" true
         (Persistence.recovery_decision (State_failed (File_rejected failure)) = Refuse_recovery)
     | _ -> Alcotest.fail "inspection failure lost its constructor");
    (match Persistence.move_aside_undecodable_result ~base_path ~keeper_name
       ~rejected_path_of:(fun path -> path ^ ".rejected-inspection") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "inspection failure started quarantine");
    Alcotest.(check string) "blocking entry remains" (Filename.basename dir) (Unix.readlink dir))
;;

let test_locked_quarantine_preserves_changed_snapshot () =
  List.iter (fun fail_inspection ->
    with_temp_dir "keeper-queue-changed-read" (fun base_path ->
      let keeper_name = "changed" in
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      Fs_compat.mkdir_p dir;
      let snapshot = Filename.concat dir Persistence.snapshot_filename in
      let replacement = Filename.concat dir "replacement" in
      let retained = Filename.concat dir "retained" in
      let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
      write snapshot "{";
      (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
       | Error (Persistence.State_failed (Persistence.File_rejected {cause=Persistence.Invalid_json; _})) -> ()
       | _ -> Alcotest.fail "initial rejection was not invalid JSON");
      let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
      write snapshot healthy;
      write replacement healthy;
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      let interleaved = ref false in
      let result = Persistence.For_testing.move_aside_with_read_interleave
        ~base_path ~keeper_name ~rejected_path_of:(fun path -> path ^ ".rejected-changed")
        ~after_read:(fun () ->
          interleaved := true;
          if fail_inspection then Unix.rename snapshot retained
          else Unix.rename replacement snapshot) in
      Alcotest.(check bool) "authoritative locked read reached interleave" true !interleaved;
      (match result with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "changed or uninspectable snapshot started quarantine");
      let actual = if fail_inspection then retained else snapshot in
      Alcotest.(check string) "current readable bytes retained" healthy
        (In_channel.with_open_bin actual In_channel.input_all);
      Alcotest.(check bool) "no quarantine journal published" false
        (Sys.file_exists (Filename.concat dir "event-queue-quarantine-v1.json"));
      Alcotest.(check bool) "no rejected destination created" false
        (Sys.file_exists (snapshot ^ ".rejected-changed")))) [false; true]
;;

let test_a_check_beside_a_live_writer_reads_again () =
  let with_queue name f =
    with_temp_dir name (fun base_path ->
      let keeper_name = "live-writer" in
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      Fs_compat.mkdir_p dir;
      let write file bytes =
        let path = Filename.concat dir file in
        Out_channel.with_open_bin path (fun oc -> output_string oc bytes);
        path
      in
      let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
      let snapshot = write Persistence.snapshot_filename healthy in
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      let rereads = ref 0 in
      let validate ~after_read ~before_reread =
        Persistence.For_testing.validate_existing_state_with_interleave ~base_path ~keeper_name
          ~after_read ~before_reread:(fun () ->
            incr rereads;
            if !rereads > 1 then failwith "the queue was read again without another write";
            before_reread ())
      in
      let classified () =
        Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name
      in
      f ~write ~healthy ~snapshot ~rereads ~validate ~classified)
  in
  let damaged = "{invalid-wal\n" in
  with_queue "keeper-queue-check-snapshot"
    (fun ~write ~healthy ~snapshot ~rereads ~validate ~classified:_ ->
    let replacement = write "replacement" healthy in
    let replaced = ref false in
    let result =
      validate
        ~after_read:(fun () ->
          if not !replaced then (
            replaced := true;
            Unix.rename replacement snapshot))
        ~before_reread:ignore
    in
    (match result with
     | Ok _ -> ()
     | Error detail ->
       Alcotest.fail ("a snapshot replaced during the read was refused: " ^ detail));
    Alcotest.(check int) "the replaced snapshot was read once more" 1 !rereads);
  with_queue "keeper-queue-check-wal"
    (fun ~write ~healthy:_ ~snapshot:_ ~rereads ~validate ~classified:_ ->
    let wal = ref None in
    let result =
      validate
        ~after_read:(fun () ->
          if Option.is_none !wal
          then wal := Some (write Persistence.transition_wal_filename damaged))
        ~before_reread:(fun () -> Option.iter Unix.unlink !wal)
    in
    (match result with
     | Ok _ -> ()
     | Error detail ->
       Alcotest.fail ("a WAL that moved during the read was judged: " ^ detail));
    Alcotest.(check int) "the moved WAL was read once more" 1 !rereads);
  with_queue "keeper-queue-check-still"
    (fun ~write ~healthy:_ ~snapshot:_ ~rereads ~validate ~classified ->
    let (_ : string) = write Persistence.transition_wal_filename damaged in
    (match validate ~after_read:ignore ~before_reread:ignore with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a damaged WAL was accepted");
    Alcotest.(check int) "files that stay still are read once" 0 !rereads;
    match classified () with
    | Error failure ->
      Alcotest.(check bool) "their damage keeps its verdict" true
        (Persistence.recovery_decision failure = Persistence.Start_quarantine)
    | Ok _ -> Alcotest.fail "a damaged WAL was accepted")
;;

let test_settled_validation_bounds_retries_and_skips_unrelated_or_quarantine_failures () =
  let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
  let damaged = "{invalid-wal\n" in
  let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
  (* 1. Continuous concurrent snapshot replacement terminates in a bounded
        number of retries instead of spinning forever. *)
  with_temp_dir "keeper-queue-bounded-retries" (fun base_path ->
    let keeper_name = "bounded-retries" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    write snapshot healthy;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let rereads = ref 0 in
    let step = ref 0 in
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () ->
          incr step;
          let replacement = Filename.concat dir (Printf.sprintf "replacement-%d" !step) in
          write replacement healthy;
          Unix.rename replacement snapshot)
        ~before_reread:(fun () -> incr rereads)
    in
    (match result with
     | Ok _ -> Alcotest.fail "continuously changing snapshot must fail closed"
     | Error _ -> ());
    Alcotest.(check int) "retries are bounded at 8" 8 !rereads;
    Alcotest.(check int) "total read attempts are bounded at 9" 9 !step);
  (* 2. An unchanged failing snapshot is never retried when only the WAL moves. *)
  with_temp_dir "keeper-queue-unchanged-snapshot" (fun base_path ->
    let keeper_name = "unchanged-snapshot" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    (* Valid JSON so [read_json_if_present] reaches [after_read], then fails
       schema decode with [Invalid_content] while [snapshot] itself never moves. *)
    write snapshot "{}";
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let rereads = ref 0 in
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () -> write wal "")
        ~before_reread:(fun () -> incr rereads)
    in
    (match result with
     | Ok _ -> Alcotest.fail "unchanged failing snapshot was accepted"
     | Error _ -> ());
    Alcotest.(check int)
      "unchanged failing snapshot is never retried when only WAL moves"
      0
      !rereads);
  (* 3. Quarantine_incomplete is never retried even when WAL changes during read. *)
  with_temp_dir "keeper-queue-no-quarantine-retry" (fun base_path ->
    let keeper_name = "no-quarantine-retry" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    let intent = Filename.concat dir "event-queue-quarantine-v1.json" in
    write snapshot healthy;
    write wal damaged;
    (match
       Persistence.For_testing.move_aside_with_sync
         ~base_path
         ~keeper_name
         ~rejected_path_of:(fun p -> p ^ ".rejected-q")
         ~sync_intent:(fun _ -> Error "stop before moving")
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "expected paused quarantine staging");
    let journal = Fs_compat.load_file intent in
    Unix.unlink intent;
    Unix.unlink wal;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let rereads = ref 0 in
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () ->
          write wal "";
          write intent journal)
        ~before_reread:(fun () -> incr rereads)
    in
    (match result with
     | Ok _ -> Alcotest.fail "Quarantine_incomplete must be rejected"
     | Error _ -> ());
    Alcotest.(check int) "Quarantine_incomplete is never retried" 0 !rereads);
  (* 4. Eio retry releases the owner lock and yields cooperatively between attempts. *)
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  with_temp_dir "keeper-queue-retry-yield" (fun base_path ->
    let keeper_name = "retry-yield" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let replacement = Filename.concat dir "replacement" in
    write snapshot healthy;
    write replacement healthy;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let start_sibling, resolve_start_sibling = Eio.Promise.create () in
    let sibling_done, resolve_sibling_done = Eio.Promise.create () in
    let sibling_scheduled = ref false in
    let replaced = ref false in
    Eio.Switch.run @@ fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.await start_sibling;
      sibling_scheduled := true;
      let (_ : State.t) =
        Persistence.load_state_result ~base_path ~keeper_name
        |> require_ok "sibling load acquired owner lock during retry"
      in
      Eio.Promise.resolve resolve_sibling_done ());
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () ->
          if not !replaced then (
            replaced := true;
            Unix.rename replacement snapshot;
            Eio.Promise.resolve resolve_start_sibling ()))
        ~before_reread:(fun () ->
          Alcotest.(check bool)
            "cooperative yield scheduled sibling fiber before retry"
            true
            !sibling_scheduled;
          Eio.Time.with_timeout_exn clock 5.0 (fun () -> Eio.Promise.await sibling_done))
    in
    match result with
    | Ok _ -> ()
    | Error detail -> Alcotest.fail ("expected settled validation to succeed: " ^ detail))
;;

let test_a_later_journal_cannot_erase_a_read_failure () =
  with_temp_dir "keeper-queue-guard-precedence" (fun base_path ->
    let keeper_name = "guard-precedence" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    let intent = Filename.concat dir "event-queue-quarantine-v1.json" in
    let replacement = Filename.concat dir "replacement" in
    let rejected path = path ^ ".rejected-precedence" in
    let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
    let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
    let damaged = "{invalid-wal\n" in
    write snapshot healthy;
    write wal damaged;
    (* Obtain an actual production journal while stopping before its first
       move. Reuse these bytes; the fixture does not implement its codec. *)
    (match Persistence.For_testing.move_aside_with_sync ~base_path ~keeper_name
       ~rejected_path_of:rejected ~sync_intent:(fun _ -> Error "pause before first move") with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "the staging interruption did not stop before moves");
    let journal = Fs_compat.load_file intent in
    Alcotest.(check string) "staging left the original WAL" damaged (Fs_compat.load_file wal);
    Unix.unlink intent;
    write replacement healthy;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let interleaved = ref false in
    let result = Persistence.For_testing.move_aside_with_read_interleave ~base_path ~keeper_name
      ~rejected_path_of:(fun _ -> Alcotest.fail "no new intent may be started")
      ~after_read:(fun () ->
        interleaved := true;
        Unix.rename replacement snapshot;
        let channel = Unix.openfile intent [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL] 0o600
          |> Unix.out_channel_of_descr in
        Fun.protect ~finally:(fun () -> close_out channel)
          (fun () -> output_string channel journal)) in
    Alcotest.(check bool) "snapshot replacement and journal appeared during locked read" true !interleaved;
    (match result with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "the later journal erased the coherence failure");
    Alcotest.(check string) "the WAL was not moved before snapshot identity refusal" damaged
      (Fs_compat.load_file wal);
    Alcotest.(check bool) "no rejected WAL was created" false (Sys.file_exists (rejected wal));
    Alcotest.(check string) "the healthy replacement stays in place" healthy (Fs_compat.load_file snapshot);
    Alcotest.(check string) "the appearing journal is retained unchanged" journal (Fs_compat.load_file intent))
;;

let test_undecodable_primary_retains_wal_and_absence_recovers () =
  with_temp_dir "keeper-primary-wal-authority" (fun base_path ->
    let keeper_name = "primary-wal-authority" in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      pending |> fun q -> Queue.enqueue q (stimulus "completed" 1.0)
              |> fun q -> Queue.enqueue q (stimulus "sibling" 2.0))
    |> require_ok "seed sibling sources";
    let selection = select_queue_entry ~base_path ~keeper_name
      ~now:3.0 ~ready:(fun _ -> true)
      |> require_ok "select" |> require_some "selection" in
    Persistence.terminalize_pending_turn_completed_result
      ~base_path ~keeper_name ~applied_at:4.0 ~selection ()
    |> require_ok "durably record completion" |> fun _ ->
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    let read path = In_channel.with_open_bin path In_channel.input_all in
    let wal_bytes = read wal in
    Alcotest.(check bool) "real transition WAL exists" true (String.length wal_bytes > 0);
    let invalid = match Yojson.Safe.from_file primary with
      | `Assoc fields -> Yojson.Safe.to_string
          (`Assoc (("schema", `String "unsupported-schema") :: List.remove_assoc "schema" fields))
      | _ -> Alcotest.fail "primary was not an object" in
    Out_channel.with_open_bin primary (fun channel -> output_string channel invalid);
    (match Persistence.load_state_result ~base_path ~keeper_name with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "valid WAL replaced undecodable primary authority");
    (match Persistence.validate_existing_state_read_only_result ~base_path ~keeper_name with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "read-only validation ignored undecodable primary");
    (match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
       (stimulus "new-source" 5.0) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "new source overwrote undecodable primary");
    Alcotest.(check string) "primary bytes retained" invalid (read primary);
    Alcotest.(check string) "WAL bytes retained" wal_bytes (read wal);
    (* Physical absence is the separate recovery contract. The complete WAL
       pre-state must recover the sibling and the exact completion receipt. *)
    Unix.unlink primary;
    let recovered = Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "WAL-only recovery after physical absence" in
    Alcotest.(check (list string)) "sibling recovered" ["sibling"]
      (post_ids (State.pending recovered));
    Alcotest.(check int) "completion outbox recovered" 1
      (List.length (State.transition_outbox recovered));
    let replay = Persistence.terminalize_pending_turn_completed_result
      ~base_path ~keeper_name ~applied_at:6.0 ~selection ()
      |> require_ok "completion replay after WAL-only recovery" in
    (match replay with
     | Persistence.Turn_terminal_committed (Persistence.Transition_already_applied _) -> ()
     | Persistence.Turn_terminal_committed
         (Persistence.Transition_applied _ | Persistence.Transition_committed_followup_failed _) ->
         Alcotest.fail "completion replay lost its disposition evidence"
     | Persistence.Turn_selection_withdrawn ->
         Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
    Alcotest.(check string) "unprojected recovery keeps WAL" wal_bytes (read wal))
;;

let test_durable_peek_ack_restart () =
  with_temp_dir "keeper-pending-v12" (fun base_path ->
    let keeper_name = "fresh-keeper" in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      let pending = Queue.enqueue pending (stimulus "one" 1.0) in
      Queue.enqueue pending (stimulus "two" 2.0))
    |> require_ok "seed durable pending";
    let selected =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "durable peek"
      |> require_some "durable selection"
    in
    let before =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "load before ack"
    in
    Alcotest.(check (list string)) "peek persisted no mutation" [ "one"; "two" ] (post_ids before);
    Persistence.ack_pending_result ~base_path ~keeper_name ~selection:selected ()
    |> require_ok "durable exact ack";
    let restarted =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "restart load"
    in
    Alcotest.(check (list string)) "restart sees only unacked source" [ "two" ] (post_ids restarted))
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

(* A one-shot enqueue replay crosses the strict snapshot durability barrier
   unless the snapshot and transition WAL are the files this process
   confirmed. *)
let once_source = stimulus "once-source" 4.

let enqueue_once ?(after_commit = fun _ -> ()) ~base_path ~keeper_name () =
  Persistence.enqueue_stimulus_once_result ~already_delivered:(fun () -> Ok false)
    ~after_commit ~base_path ~keeper_name once_source

let once_source_pending state =
  List.exists (fun (selection : State.pending_selection) ->
    String.equal selection.source.post_id once_source.post_id)
    (State.pending_selections state)

let expect_error label = function
  | Error _ -> ()
  | Ok _ -> Alcotest.fail label

let test_once_uncertain_rename_requires_durability_confirmation () =
  with_temp_dir "keeper-once-uncertain-rename" (fun base_path ->
    let keeper_name = "uncertain-once" in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [stimulus "a" 1.])
      |> require_ok "seed";
    let read () = Persistence.load_state_result ~base_path ~keeper_name |> require_ok "read" in
    let initial = read () in
    let enqueued =
      State.with_pending (Queue.enqueue (State.pending initial) once_source) initial
      |> State.with_revision (Int64.succ (State.revision initial)) in
    let primary = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
      Persistence.snapshot_filename in
    let fail_after_rename path state =
      match Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_file:(fun _ -> ())
        ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "parent")))
        path (Keeper_event_queue_snapshot_codec.encode_state state) with
      | Error ({ stage = Fs_compat.After_rename; _ } as error) ->
          Error (Fs_compat.atomic_replace_failure_to_string error)
      | Error _ -> Alcotest.fail "fixture failed before rename"
      | Ok () -> Alcotest.fail "fixture unexpectedly synced parent" in
    expect_error "uncertain write succeeded" (fail_after_rename primary enqueued);
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    Alcotest.(check bool) "source visible despite sync failure" true
      (once_source_pending (read ()));
    let confirmations = ref 0 in
    let failed_notifications = ref 0 in
    with_state_change_observer (fun () -> incr failed_notifications) (fun () ->
      expect_error "strict replay skipped failing durability confirmation"
        (Persistence.For_testing.enqueue_stimulus_once_with_confirmation
          ~confirm_snapshot:(fun path state ->
            incr confirmations; fail_after_rename path state)
          ~already_delivered:(fun () -> Ok false)
          ~base_path ~keeper_name once_source));
    Alcotest.(check int) "same source retried the barrier" 1 !confirmations;
    Alcotest.(check int) "failed durability confirmation does not notify" 0 !failed_notifications;
    let before = In_channel.with_open_bin primary In_channel.input_all in
    let notifications = ref 0 in
    let publications = ref 0 in
    with_state_change_observer (fun () -> incr notifications) (fun () ->
      enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
        |> require_ok "real strict durability confirmation" |> ignore);
    Alcotest.(check int) "confirmed snapshot notifies once" 1 !notifications;
    Alcotest.(check int) "confirmed snapshot republishes once" 1 !publications;
    Alcotest.(check string) "confirmation preserves snapshot bytes" before
      (In_channel.with_open_bin primary In_channel.input_all);
    Alcotest.(check int64) "confirmation preserves committed revision"
      (State.revision enqueued) (State.revision (read ()));
    let confirmed = Unix.lstat primary in
    with_state_change_observer (fun () -> incr notifications) (fun () ->
      enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
        |> require_ok "replay after confirmation" |> ignore);
    Alcotest.(check int) "replay after confirmation does not notify" 1 !notifications;
    Alcotest.(check int) "replay after confirmation does not republish" 1 !publications;
    Alcotest.(check bool) "replay after confirmation leaves the file in place" true
      (same_file_identity confirmed (Unix.lstat primary)))

(* What lets a replay skip the barrier is that the snapshot and the
   transition WAL are the files this process confirmed. A writer that puts
   the same bytes back, or a WAL that appears or goes, is not that. *)
let test_once_replay_crosses_the_barrier_again_after_the_files_change () =
  with_temp_dir "keeper-once-files-change" (fun base_path ->
    let keeper_name = "files-change" in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [stimulus "a" 1.])
      |> require_ok "seed";
    let read () = Persistence.load_state_result ~base_path ~keeper_name |> require_ok "read" in
    let notifications = ref 0 in
    let publications = ref 0 in
    let enqueue label =
      with_state_change_observer (fun () -> incr notifications) (fun () ->
        enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
        |> require_ok label |> ignore)
    in
    let check_counts label expected =
      Alcotest.(check (pair int int)) label (expected, expected) (!notifications, !publications)
    in
    let directory =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat directory Persistence.snapshot_filename in
    let wal = Filename.concat directory Persistence.transition_wal_filename in
    enqueue "first enqueue";
    check_counts "first enqueue writes and publishes" 1;
    let revision = State.revision (read ()) in
    enqueue "replay";
    check_counts "replay of the confirmed files is quiet" 1;
    let same_bytes = In_channel.with_open_bin primary In_channel.input_all in
    Fs_compat.save_file_atomic primary same_bytes |> require_ok "same bytes, another file";
    enqueue "replay after the snapshot was replaced";
    check_counts "replaced snapshot is confirmed and published again" 2;
    enqueue "replay after the new confirmation";
    check_counts "new confirmation makes the replay quiet again" 2;
    (* Compaction leaves an absent WAL absent; a transition would create it. *)
    Alcotest.(check bool) "no WAL before the change" false (Sys.file_exists wal);
    Out_channel.with_open_bin wal (fun (_ : out_channel) -> ());
    enqueue "replay after the WAL changed";
    check_counts "changed WAL is confirmed and published again" 3;
    enqueue "replay after the WAL confirmation";
    check_counts "WAL confirmation makes the replay quiet again" 3;
    Alcotest.(check int64) "replays never advance the revision" revision
      (State.revision (read ())))

(* A Keeper that has finished a turn keeps its transition WAL, and the next
   transition appends to that file in place: same inode, larger size. A
   replay after that must cross the barrier again, and so must one after the
   WAL is gone. *)
let test_once_replay_crosses_the_barrier_again_after_a_transition () =
  with_temp_dir "keeper-once-after-transition" (fun base_path ->
    let keeper_name = "after-transition" in
    Persistence.update_result ~base_path ~keeper_name (fun _ ->
      queue [stimulus "first" 1.; stimulus "second" 2.; stimulus "third" 3.])
      |> require_ok "seed";
    let publications = ref 0 in
    let enqueue label =
      enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
      |> require_ok label |> ignore
    in
    let complete_next applied_at =
      let selection = select_queue_entry ~base_path ~keeper_name
        ~now:applied_at ~ready:(fun _ -> true)
        |> require_ok "select" |> require_some "selection" in
      Persistence.terminalize_pending_turn_completed_result
        ~base_path ~keeper_name ~applied_at ~selection ()
      |> require_ok "complete a turn" |> ignore
    in
    (* The ledger side of the projection is not under test here. *)
    let project () =
      Persistence.project_transition_outbox_result
        ~append_before_retire:(fun _ _ -> Ok ())
        ~retain_previous:(fun _ -> true)
        ~base_path ~keeper_name
      |> require_ok "project the turn receipt"
    in
    let wal = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
      Persistence.transition_wal_filename in
    enqueue "first enqueue";
    complete_next 10.;
    Alcotest.(check bool) "the transition wrote the WAL" true
      ((Unix.lstat wal).st_size > 0);
    enqueue "replay after the first transition";
    Alcotest.(check int) "a new WAL is confirmed and published" 2 !publications;
    enqueue "quiet replay";
    Alcotest.(check int) "then the replay is quiet" 2 !publications;
    project ();
    enqueue "replay after the projection";
    Alcotest.(check int) "a projected receipt is confirmed and published" 3 !publications;
    let before_append = Unix.lstat wal in
    complete_next 11.;
    let after_append = Unix.lstat wal in
    Alcotest.(check bool) "the second transition appended in place" true
      (before_append.st_ino = after_append.st_ino
       && after_append.st_size > before_append.st_size);
    enqueue "replay after the append";
    Alcotest.(check int) "an appended WAL is confirmed and published" 4 !publications;
    enqueue "quiet replay after the append";
    Alcotest.(check int) "then the replay is quiet again" 4 !publications;
    Sys.remove wal;
    enqueue "replay after the WAL is gone";
    Alcotest.(check int) "a removed WAL is confirmed and published" 5 !publications;
    enqueue "quiet replay without a WAL";
    Alcotest.(check int) "then the replay is quiet once more" 5 !publications)

(* The record is kept only after the publication returns. A publication that
   raised left the state durable but unannounced, and the next replay is the
   one that announces it. *)
let test_once_replay_publishes_what_a_raising_publication_did_not () =
  with_temp_dir "keeper-once-raising-publication" (fun base_path ->
    let keeper_name = "raising-publication" in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [stimulus "a" 1.])
      |> require_ok "seed";
    let read () = Persistence.load_state_result ~base_path ~keeper_name |> require_ok "read" in
    let enqueue after_commit = enqueue_once ~after_commit ~base_path ~keeper_name () in
    (match enqueue (fun _ -> failwith "injected publication failure") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a raising publication was reported as committed");
    Alcotest.(check bool) "the source is durable" true (once_source_pending (read ()));
    (* The replay that writes the state again can raise the same way. *)
    (match enqueue (fun _ -> failwith "injected replay publication failure") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a raising replay publication was reported as committed");
    let publications = ref 0 in
    enqueue (fun _ -> incr publications) |> require_ok "replay" |> ignore;
    Alcotest.(check int) "the replay publishes the source once" 1 !publications;
    enqueue (fun _ -> incr publications) |> require_ok "second replay" |> ignore;
    Alcotest.(check int) "the next replay is quiet" 1 !publications)

(* The maintenance tick's Ask pass replays this for every answered Ask of a
   Keeper that is not running. Each replay used to rewrite the snapshot and
   send the Librarian work (#43350). *)
let test_durable_enqueue_waiting_event_is_sent_once () =
  with_temp_dir "keeper-queue-waiting-event" (fun base_path ->
    let events = ref 0 in
    Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id:"queue-waiting-event"
      ~callback:(fun (event : Masc.Sse.external_event) ->
        if Json_util.assoc_string_opt "type" event.ext_payload
           = Some "keeper_waiting_inventory_changed"
        then incr events) ();
    Fun.protect
      ~finally:(fun () -> Masc.Sse.unsubscribe_external "queue-waiting-event")
      (fun () ->
        Eio_main.run (fun _env ->
          let enqueue () =
            Registry_event_queue.enqueue_stimulus_once_durable_result ~base_path
              "scoped-queue" (stimulus "scoped-source" 1.0) in
          (match enqueue () with
           | Registry_event_queue.Stimulus_enqueued -> ()
           | _ -> Alcotest.fail "durable stimulus was not committed");
          Alcotest.(check int) "the committed stimulus sends the change" 1 !events;
          (match enqueue () with
           | Registry_event_queue.Stimulus_already_present -> ()
           | _ -> Alcotest.fail "durable stimulus replay was not idempotent");
          Alcotest.(check int) "idempotent replay sends no new event" 1 !events)))
;;

(* #43494. Registration reads the durable queue into the Keeper's queue
   cell, then takes the lifecycle key lock to install the entry. The test
   holds that lock, waits until registration has read its queue (the snapshot
   read counter moves), and commits a source the way producers do, with a
   publish. The commit waits for the read to release the owner lock, so the
   read cannot see it, and the entry is not installed yet. The commit
   publishes to the cell, which the entry installed afterwards holds. *)
let registration_meta keeper_name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ])
  with
  | Ok meta -> meta
  | Error detail -> Alcotest.fail ("keeper meta fixture failed: " ^ detail)
;;

(* Registration reads the queue, then waits for the lifecycle key lock to
   install its entry. The test holds that lock, waits on the clock until the
   read has happened, runs [between], and lets the install go. *)
let queue_read_deadline_s = 30.0
let queue_read_poll_interval_s = 0.001

let wait_for_a_queue_read ~clock ~reads_before =
  let deadline = Eio.Time.now clock +. queue_read_deadline_s in
  let rec wait () =
    if Persistence.For_testing.snapshot_cache_reads () > reads_before then ()
    else if Eio.Time.now clock > deadline
    then
      Alcotest.failf
        "registration never read its queue: %d snapshot reads before it, %d now"
        reads_before
        (Persistence.For_testing.snapshot_cache_reads ())
    else (
      Eio.Time.sleep clock queue_read_poll_interval_s;
      wait ())
  in
  wait ()
;;

let register_around_its_first_read ~clock ~base_path ~keeper_name ~register ~between =
  Eio.Switch.run @@ fun sw ->
  let registered, set_registered = Eio.Promise.create () in
  Masc.Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
    let reads_before = Persistence.For_testing.snapshot_cache_reads () in
    Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve set_registered (register ()));
    wait_for_a_queue_read ~clock ~reads_before;
    between ());
  Eio.Promise.await registered
;;

type registration_outcome =
  | Registered
  | Refused_queue_unavailable
  | Refused_otherwise

let register_offline ~base_path name meta =
  match Masc.Keeper_registry.register_offline_if_admitted ~base_path name meta with
  | Ok (_ : Masc.Keeper_registry.registry_entry) -> Registered
  | Error (Masc.Keeper_registry.Registration_event_queue_unavailable _) -> Refused_queue_unavailable
  | Error (_ : Masc.Keeper_registry.registration_error) -> Refused_otherwise
;;

let register_restart ~base_path name meta =
  match Masc.Keeper_registry.register_restarting ~base_path name meta with
  | Ok (_ : Masc.Keeper_registry.registry_entry) -> Registered
  | Error (Masc.Keeper_registry.Restart_event_queue_unavailable _) -> Refused_queue_unavailable
  | Error (_ : Masc.Keeper_registry.register_restarting_error) -> Refused_otherwise
;;

let test_registered_queue_publishes_committed_priority () =
  Eio_main.run @@ fun _ ->
  with_temp_dir "keeper-commit-priority" (fun base_path ->
    let base_path = Unix.realpath base_path in
    let keeper_name = "commit-priority" in
    let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
    (match register_offline ~base_path keeper_name (registration_meta keeper_name) with
     | Registered -> ()
     | Refused_queue_unavailable | Refused_otherwise -> Alcotest.fail "registration refused");
    let enqueue source =
      require (Registry_event_queue.enqueue_durable_result ~base_path keeper_name source)
    in
    let resolution : Queue.hitl_resolution =
      { approval_id = "approved"; decision = Hitl_approved
      ; channel = Keeper_continuation_channel.unrouted "priority test" }
    in
    let urgent : Queue.stimulus =
      { post_id = Queue.hitl_resolution_post_id resolution
      ; urgency = Immediate; arrived_at = 2.; payload = Hitl_resolved resolution }
    in
    enqueue (stimulus "older" 1.);
    enqueue urgent;
    let check_published () =
      let durable = require (Persistence.load_result ~base_path ~keeper_name) in
      let registered = require (Registry_event_queue.snapshot_result ~base_path keeper_name) in
      Alcotest.(check (list string)) "resolution precedes older normal work"
        [ urgent.post_id; "older" ] (post_ids durable);
      Alcotest.(check (list string)) "the live queue follows the committed order"
        (post_ids durable) (post_ids registered);
      List.iter
        (fun queue ->
           match Queue.peek queue with
           | Some source when Queue.stimulus_identity_equal source urgent -> ()
           | Some _ | None -> Alcotest.fail "the original decision was replaced")
        [ durable; registered ]
    in
    check_published ();
    enqueue urgent;
    check_published ();
    let conflict =
      { urgent with payload = Hitl_resolved { resolution with decision = Hitl_rejected "later" } }
    in
    Alcotest.(check bool) "reject a different decision with the same id" true
      (Result.is_error
         (Registry_event_queue.enqueue_durable_result ~base_path keeper_name conflict));
    check_published ())
;;

let check_registration_sees_a_commit_before_its_install ~label ~with_prior register =
  Eio_main.run @@ fun env ->
  with_temp_dir ("keeper-registration-race-" ^ label) (fun base_path ->
    let base_path = Unix.realpath base_path in
    let keeper_name = "registration-race" in
    let meta = registration_meta keeper_name in
    (if with_prior
     then
       match Masc.Keeper_registry.register_offline_if_admitted ~base_path keeper_name meta with
       | Ok (_ : Masc.Keeper_registry.registry_entry) -> ()
       | Error (_ : Masc.Keeper_registry.registration_error) ->
         Alcotest.fail (label ^ ": the prior registration was refused"));
    let outcome =
      register_around_its_first_read ~clock:(Eio.Stdenv.clock env) ~base_path ~keeper_name
        ~register:(fun () -> register ~base_path keeper_name meta)
        ~between:(fun () ->
          match
            Registry_event_queue.enqueue_durable_result ~base_path keeper_name
              (stimulus "committed-before-install" 1.0)
          with
          | Ok () -> ()
          | Error detail -> Alcotest.fail detail)
    in
    (match outcome with
     | Registered -> ()
     | Refused_queue_unavailable | Refused_otherwise ->
       Alcotest.fail (label ^ ": registration refused"));
    match Registry_event_queue.snapshot_result ~base_path keeper_name with
    | Error detail -> Alcotest.fail detail
    | Ok queue ->
      Alcotest.(check (list string))
        (label ^ ": the installed entry holds the committed source")
        [ "committed-before-install" ]
        (post_ids queue))
;;

(* Nothing is registered when the commit lands. *)
let test_registration_sees_a_commit_before_its_install () =
  check_registration_sees_a_commit_before_its_install ~label:"register" ~with_prior:false
    register_offline
;;

(* The entry the restart replaces is still registered when the commit lands. *)
let test_restart_registration_sees_a_commit_before_its_install () =
  check_registration_sees_a_commit_before_its_install ~label:"restart" ~with_prior:true
    register_restart
;;

let test_multi_entry_fifo_transition_outbox_has_no_hol_deadlock () =
  with_temp_dir "keeper-fifo-outbox" (fun base_path ->
    let keeper_name = "fifo-outbox-keeper" in
    let src1 = stimulus "fifo-src-1" 10.0 in
    let src2 = stimulus "fifo-src-2" 20.0 in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [ src1; src2 ])
    |> require_ok "seed two pending sources";
    let selections =
      Persistence.pending_selections_result ~base_path ~keeper_name
      |> require_ok "load selections"
    in
    let sel1, sel2 =
      match selections with
      | [ a; b ] -> a, b
      | other -> Alcotest.failf "expected 2 selections, got %d" (List.length other)
    in
    let r1 =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name ~applied_at:100.0 ~selection:sel1 ()
        |> require_ok "commit first terminal ACK"
      with
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_applied r | Persistence.Transition_already_applied r) -> r
      | _ -> Alcotest.fail "expected first transition receipt"
    in
    (* Without projecting r1 first, commit a second transition concurrently:
       previously blocked by the 1-slot HoL transition outbox deadlock. *)
    let cancellation : State.accepted_cancellation =
      { source = sel2.source
      ; source_incarnation = sel2.admitted_revision
      ; operator_operation_id = "cancel-fifo-src-2"
      ; reason = "concurrent cancellation while first transition awaits projection"
      }
    in
    let r2 =
      match
        Persistence.cancel_pending_accepted_result
          ~base_path ~keeper_name ~applied_at:101.0 ~cancellation ()
        |> require_ok "commit second transition without HoL deadlock"
      with
      | Persistence.Transition_applied r | Persistence.Transition_already_applied r -> r
      | Persistence.Transition_committed_followup_failed { detail; _ } ->
        Alcotest.fail detail
    in
    let reloaded =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "reload state with two unprojected transitions"
    in
    Alcotest.(check int) "both unprojected transitions retained in FIFO outbox"
      2 (List.length (State.transition_outbox reloaded));
    let outbox_ids =
      List.map (fun (e : State.outbox_entry) -> e.receipt.transition_id)
        (State.transition_outbox reloaded)
    in
    Alcotest.(check (list string)) "FIFO order preserved across WAL replay"
      [ r1.transition_id; r2.transition_id ] outbox_ids;
    (* Projecting entry #2 by transition_id retires only #2 and preserves #1. *)
    Persistence.project_transition_outbox_entry_result
      ~transition_id:r2.transition_id
      ~append_before_retire:(fun _ entry ->
        Alcotest.(check string) "projects exact target #2" r2.transition_id
          entry.receipt.transition_id;
        Ok ())
      ~retain_previous:(fun _ -> true)
      ~base_path ~keeper_name
    |> require_ok "project second transition directly";
    let after_second =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "reload after projecting #2"
    in
    Alcotest.(check (list string)) "first transition still awaits projection"
      [ r1.transition_id ]
      (List.map (fun (e : State.outbox_entry) -> e.receipt.transition_id)
         (State.transition_outbox after_second));
    (* Projecting an already-retired transition_id while another entry (#1)
       remains queued must return Ok () idempotently without passing #1 to
       append_before_retire. *)
    let retired_callback_calls = ref 0 in
    Persistence.project_transition_outbox_entry_result
      ~transition_id:r2.transition_id
      ~append_before_retire:(fun _ entry ->
        incr retired_callback_calls;
        Alcotest.failf "must not project unrelated entry %s" entry.receipt.transition_id)
      ~retain_previous:(fun _ -> true)
      ~base_path ~keeper_name
    |> require_ok "idempotent replay of already-retired transition_id";
    Alcotest.(check int) "append_before_retire not invoked for retired transition_id"
      0 !retired_callback_calls;
    (* Projecting FIFO head drains remaining entry #1. *)
    Persistence.project_transition_outbox_result
      ~append_before_retire:(fun _ entry ->
        Alcotest.(check string) "projects remaining head #1" r1.transition_id
          entry.receipt.transition_id;
        Ok ())
      ~retain_previous:(fun _ -> true)
      ~base_path ~keeper_name
    |> require_ok "project remaining head transition";
    let settled =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "reload settled state"
    in
    Alcotest.(check int) "outbox drained cleanly" 0
      (List.length (State.transition_outbox settled)))
;;

(* The snapshot keeps a control character as a space. A server that stops after
   it saved the snapshot and before it emptied the journal reads both. *)
let test_a_reason_with_control_characters_survives_a_stop_between_the_files () =
  with_temp_dir "keeper-reason-journal" (fun base_path ->
    let keeper_name = "reason-journal-keeper" in
    Persistence.update_result ~base_path ~keeper_name (fun _ ->
      queue [ stimulus "withdrawn" 10.0 ])
    |> require_ok "seed one pending source";
    let selection =
      match
        Persistence.pending_selections_result ~base_path ~keeper_name
        |> require_ok "load the selection"
      with
      | [ selection ] -> selection
      | other -> Alcotest.failf "expected 1 selection, got %d" (List.length other)
    in
    let cancellation : State.accepted_cancellation =
      { source = selection.source
      ; source_incarnation = selection.admitted_revision
      ; operator_operation_id = "cancel-withdrawn"
      ; reason = "printed \027[31mred\027[0m text"
      }
    in
    (match
       Persistence.cancel_pending_accepted_result
         ~base_path ~keeper_name ~applied_at:20.0 ~cancellation ()
       |> require_ok "commit the cancellation"
     with
     | Persistence.Transition_applied _ -> ()
     | Persistence.Transition_already_applied _
     | Persistence.Transition_committed_followup_failed _ ->
       Alcotest.fail "expected a fresh cancellation");
    let journal =
      Filename.concat
        (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
        Persistence.transition_wal_filename
    in
    let line = Fs_compat.load_file journal in
    Persistence.project_transition_outbox_result
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> true)
      ~base_path ~keeper_name
    |> require_ok "save the snapshot and empty the journal";
    Fs_compat.save_file journal line;
    let reopened =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "open the queue with its old journal line"
    in
    Alcotest.(check int) "the cancellation is not applied again" 0
      (List.length (State.transition_outbox reopened)))
;;

(* Red-Team P0-6: multi-entry WAL crash/reload after [retain_previous = false]
   projection must NEVER trigger [Invalid_content -> Start_quarantine], the
   state-change observer must fire strictly AFTER WAL compaction, fairness
   recency must scan FIFO outbox newest-first, and pending/outbox cardinality
   bounds must fail closed. *)
let test_multi_entry_wal_evicted_receipt_and_observer_order () =
  with_temp_dir "keeper-p06-wal" (fun base_path ->
    let keeper_name = "p06-wal-keeper" in
    let src1 = { (stimulus "p06-src-1" 10.0) with urgency = Queue.Normal } in
    let src2 = { (stimulus "p06-src-2" 20.0) with urgency = Queue.Low } in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [ src1; src2 ])
    |> require_ok "seed two pending sources";
    let sel1, sel2 =
      match Persistence.pending_selections_result ~base_path ~keeper_name |> require_ok "selections" with
      | [ a; b ] -> a, b
      | other -> Alcotest.failf "expected 2 selections, got %d" (List.length other)
    in
    let r1 =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name ~applied_at:100.0 ~selection:sel1 ()
        |> require_ok "commit first transition"
      with
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_applied r | Persistence.Transition_already_applied r) -> r
      | _ -> Alcotest.fail "expected r1"
    in
    let r2 =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name ~applied_at:101.0 ~selection:sel2 ()
        |> require_ok "commit second transition"
      with
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_applied r | Persistence.Transition_already_applied r) -> r
      | _ -> Alcotest.fail "expected r2"
    in
    (* Check newest-first derived_last_non_immediate_served over [Normal; Low]. *)
    let loaded_two =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "load state with 2 outbox entries"
    in
    Alcotest.(check bool)
      "derived_last_non_immediate_served scans FIFO outbox newest-first (Low)"
      true
      (State.last_non_immediate_served loaded_two = Some Queue.Low);
    (* Capture the 2-entry WAL bytes before projection so we can simulate
       a crash / lock-free reader seeing the stale 2-entry WAL alongside the
       post-E2 snapshot where E1 was evicted by [retain_previous = false]. *)
    let wal_path =
      Filename.concat
        (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
        Persistence.transition_wal_filename
    in
    let two_entry_wal = Fs_compat.load_file wal_path in
    Alcotest.(check bool) "two-entry WAL is non-empty" true (String.length two_entry_wal > 0);
    (* Install observer verifying WAL is ALREADY compacted when observer runs. *)
    let observer_saw_empty_wal = ref None in
    Fun.protect
      ~finally:(fun () ->
        Persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ()))
      (fun () ->
        Persistence.install_state_change_observer (fun ~base_path:bp ~keeper_name:kn ->
          if String.equal bp base_path && String.equal kn keeper_name
          then
            let bytes =
              if Sys.file_exists wal_path then Fs_compat.load_file wal_path else ""
            in
            observer_saw_empty_wal := Some (String.equal bytes ""));
        Persistence.project_transition_outbox_entry_result
          ~transition_id:r1.transition_id
          ~append_before_retire:(fun _ _ -> Ok ())
          ~retain_previous:(fun _ -> false)
          ~base_path
          ~keeper_name
        |> require_ok "project E1 with retain_previous=false");
    Alcotest.(check (option bool))
      "observer fires strictly AFTER WAL compaction"
      (Some true)
      !observer_saw_empty_wal;
    (* Project E2 with retain_previous=false, evicting E1 from snapshot. *)
    Persistence.project_transition_outbox_entry_result
      ~transition_id:r2.transition_id
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> false)
      ~base_path
      ~keeper_name
    |> require_ok "project E2 with retain_previous=false";
    (* Restore stale 2-entry WAL [Row1(E1); Row2(E2)] alongside post-E2 snapshot. *)
    Fs_compat.save_file wal_path two_entry_wal;
    (* Both lock-free read-only validation and lock-free observation must succeed
       without triggering Invalid_content -> Start_quarantine! *)
    (match
       Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name
     with
     | Ok st ->
       Alcotest.(check int) "read-only replay yields drained outbox" 0
         (List.length (State.transition_outbox st))
     | Error failure ->
       Alcotest.failf
         "stale 2-entry WAL after retain_previous=false must not quarantine: %s"
         (Persistence.read_only_failure_to_string failure));
    (match Persistence.observe_state_result ~base_path ~keeper_name with
     | Ok st ->
       Alcotest.(check int) "lock-free observer succeeds cleanly" 0
         (List.length (State.transition_outbox st))
     | Error errs ->
       Alcotest.failf
         "lock-free observer failed on stale 2-entry WAL (%d errors)"
         (List.length errs));
    let snapshot = Filename.concat (Filename.dirname wal_path) Persistence.snapshot_filename in
    let before = Fs_compat.load_file snapshot in
    List.iter (fun prior ->
      let seen =
        Persistence.unique_delivery_seen_result ~base_path ~keeper_name
          ~already_delivered:(fun () -> Ok prior) src1
        |> require_ok "routing can consult the projected receipt"
      in
      Alcotest.(check bool) "routing sees the earlier result" prior seen;
      Alcotest.(check string) "a probe cannot retire a candidate's WAL"
        two_entry_wal (Fs_compat.load_file wal_path);
      Alcotest.(check string) "candidate snapshot unchanged" before (Fs_compat.load_file snapshot))
      [true; false];
    (* Authoritative load must succeed AND compact the absorbed stale WAL. *)
    let recovered =
      Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "authoritative load recovers and compacts stale 2-entry WAL"
    in
    Alcotest.(check int) "recovered outbox empty" 0
      (List.length (State.transition_outbox recovered));
    Alcotest.(check string) "stale 2-entry WAL compacted on load" ""
      (Fs_compat.load_file wal_path);
    (* Out-of-order HoL projection (E2 projected first, then E1 projected second
       with retain_previous=false evicting E2): restoring the stale [Row1(E1); Row2(E2)]
       WAL alongside S_after_E1 must recover cleanly via bidirectional causal
       absorption without triggering Invalid_content -> Start_quarantine! *)
    let ooo_keeper = "wal-out-of-order-hol" in
    Persistence.update_result ~base_path ~keeper_name:ooo_keeper (fun _ ->
      queue [ stimulus "ooo-e1" 1.0; stimulus "ooo-e2" 2.0 ])
    |> require_ok "seed out-of-order queue";
    let ooo_state =
      Persistence.load_state_result ~base_path ~keeper_name:ooo_keeper
      |> require_ok "load ooo state"
    in
    let ooo_sel1, ooo_sel2 =
      match State.pending_selections ooo_state with
      | [ a; b ] -> a, b
      | other -> Alcotest.failf "expected 2 ooo selections, got %d" (List.length other)
    in
    let ooo_r1 =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name:ooo_keeper ~applied_at:200.0 ~selection:ooo_sel1 ()
        |> require_ok "commit ooo E1"
      with
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_applied r | Persistence.Transition_already_applied r) -> r
      | _ -> Alcotest.fail "expected ooo r1"
    in
    let ooo_r2 =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name:ooo_keeper ~applied_at:201.0 ~selection:ooo_sel2 ()
        |> require_ok "commit ooo E2"
      with
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_applied r | Persistence.Transition_already_applied r) -> r
      | _ -> Alcotest.fail "expected ooo r2"
    in
    let ooo_wal_path =
      Filename.concat
        (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) ooo_keeper)
        Persistence.transition_wal_filename
    in
    let ooo_two_entry_wal = Fs_compat.load_file ooo_wal_path in
    (* Project E2 FIRST (HoL skip), then E1 SECOND (evicting E2 from snapshot). *)
    Persistence.project_transition_outbox_entry_result
      ~transition_id:ooo_r2.transition_id
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> false)
      ~base_path
      ~keeper_name:ooo_keeper
    |> require_ok "project ooo E2 out-of-order";
    Persistence.project_transition_outbox_entry_result
      ~transition_id:ooo_r1.transition_id
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> false)
      ~base_path
      ~keeper_name:ooo_keeper
    |> require_ok "project ooo E1 second, evicting E2";
    Fs_compat.save_file ooo_wal_path ooo_two_entry_wal;
    (match
       Persistence.validate_existing_state_read_only_classified_result
         ~base_path ~keeper_name:ooo_keeper
     with
     | Ok st ->
       Alcotest.(check int) "ooo read-only replay yields drained outbox" 0
         (List.length (State.transition_outbox st))
     | Error failure ->
       Alcotest.failf
         "out-of-order HoL 2-entry WAL must not quarantine: %s"
         (Persistence.read_only_failure_to_string failure));
    (match Persistence.observe_state_result ~base_path ~keeper_name:ooo_keeper with
     | Ok st ->
       Alcotest.(check int) "ooo lock-free observer succeeds cleanly" 0
         (List.length (State.transition_outbox st))
     | Error errs ->
       Alcotest.failf
         "ooo lock-free observer failed (%d errors)" (List.length errs));
    let ooo_recovered =
      Persistence.load_state_result ~base_path ~keeper_name:ooo_keeper
      |> require_ok "ooo authoritative load recovers and compacts stale WAL"
    in
    Alcotest.(check int) "ooo recovered outbox empty" 0
      (List.length (State.transition_outbox ooo_recovered));
    Alcotest.(check string) "ooo stale 2-entry WAL compacted on load" ""
      (Fs_compat.load_file ooo_wal_path);
    (* Unanchored/foreign WAL placed alongside S_after_E1 must STILL fail closed. *)
    Fs_compat.save_file ooo_wal_path two_entry_wal;
    (match
       Persistence.validate_existing_state_read_only_classified_result
         ~base_path ~keeper_name:ooo_keeper
     with
     | Error failure ->
       Alcotest.(check bool) "foreign WAL still maps to Start_quarantine" true
         (Persistence.recovery_decision failure = Persistence.Start_quarantine)
     | Ok _ -> Alcotest.fail "foreign WAL must be rejected");
    Fs_compat.save_file ooo_wal_path "";
    (* Red-Team Round 4 P2-3: a divergent UNPROJECTED row2 appended after a
       projected row1 (with rev(row2.pre_state) < rev(snapshot)) MUST fail
       closed with Invalid_content -> Start_quarantine instead of being
       silently absorbed via speculative forward causality! *)
    let div_keeper = "wal-divergent-unprojected-row2" in
    Persistence.update_result ~base_path ~keeper_name:div_keeper (fun _ ->
      queue [ stimulus "div-e1" 1.0; stimulus "div-e2" 2.0 ])
    |> require_ok "seed divergent keeper queue";
    let div_sel1, div_sel2 =
      match
        Persistence.pending_selections_result ~base_path ~keeper_name:div_keeper
        |> require_ok "div selections"
      with
      | [ a; b ] -> a, b
      | other -> Alcotest.failf "expected 2 div selections, got %d" (List.length other)
    in
    let div_r1 =
      match
        Persistence.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name:div_keeper ~applied_at:300.0 ~selection:div_sel1 ()
        |> require_ok "commit div E1"
      with
      | Persistence.Turn_terminal_committed
          (Persistence.Transition_applied r | Persistence.Transition_already_applied r) -> r
      | _ -> Alcotest.fail "expected div r1"
    in
    let div_dir =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) div_keeper
    in
    let div_snap_path = Filename.concat div_dir Persistence.snapshot_filename in
    let div_wal_path = Filename.concat div_dir Persistence.transition_wal_filename in
    let snap_after_e1_only = Fs_compat.load_file div_snap_path in
    let wal_after_e1_only = Fs_compat.load_file div_wal_path in
    (* Commit E2 to produce a real WAL [row1(E1); row2(E2)] where row2.pre_state
       contains E1 in its transition_outbox. *)
    ignore
      (Persistence.terminalize_pending_turn_completed_result
         ~base_path ~keeper_name:div_keeper ~applied_at:301.0 ~selection:div_sel2 ()
       |> require_ok "commit div E2 for WAL fixture");
    let divergent_two_row_wal = Fs_compat.load_file div_wal_path in
    (* Rewind disk to S_after_E1 (E2 never happened), project ONLY E1, and
       advance the snapshot revision past row2.pre_state via unrelated updates. *)
    Fs_compat.save_file div_snap_path snap_after_e1_only;
    Fs_compat.save_file div_wal_path wal_after_e1_only;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    Persistence.project_transition_outbox_entry_result
      ~transition_id:div_r1.transition_id
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> false)
      ~base_path
      ~keeper_name:div_keeper
    |> require_ok "project only E1 on divergent branch";
    for i = 1 to 5 do
      Persistence.update_result ~base_path ~keeper_name:div_keeper (fun q ->
        Queue.enqueue q (stimulus (Printf.sprintf "div-unrelated-%d" i) (400.0 +. float_of_int i)))
      |> require_ok "advance divergent snapshot revision"
    done;
    (* Place [row1(E1); row2(E2_unprojected)] alongside the snapshot where E1 is
       projected, E2 was NEVER projected/evicted, and rev(row2) < rev(snapshot). *)
    Fs_compat.save_file div_wal_path divergent_two_row_wal;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    (match
       Persistence.validate_existing_state_read_only_classified_result
         ~base_path ~keeper_name:div_keeper
     with
     | Error failure ->
       Alcotest.(check bool)
         "unprojected divergent row2 after projected row1 fails closed to Start_quarantine"
         true
         (Persistence.recovery_decision failure = Persistence.Start_quarantine)
     | Ok _ ->
       Alcotest.fail "unprojected divergent row2 must NOT be silently absorbed");
    (match Persistence.load_state_result ~base_path ~keeper_name:div_keeper with
     | Error _ -> ()
     | Ok _ ->
       Alcotest.fail "authoritative load must fail closed on unprojected divergent row2");
    Alcotest.(check string)
      "divergent WAL bytes retained untouched on refusal"
      divergent_two_row_wal
      (Fs_compat.load_file div_wal_path);
    (* Verify evicted_transition_ids round-trip and wire validation invariants. *)
    let ooo_reloaded =
      Persistence.load_state_result ~base_path ~keeper_name:ooo_keeper
      |> require_ok "reload ooo state with evicted_transition_ids"
    in
    Alcotest.(check (list string))
      "evicted_transition_ids durably records evicted ooo_r2"
      [ ooo_r2.transition_id ]
      (State.evicted_transition_ids ooo_reloaded);
    let evicted_json = State.to_yojson ooo_reloaded in
    let duplicate_evicted_json =
      match evicted_json with
      | `Assoc fields ->
        `Assoc
          (List.map
             (function
               | "evicted_transition_ids", `List [ id ] ->
                 "evicted_transition_ids", `List [ id; id ]
               | kv -> kv)
             fields)
      | _ -> Alcotest.fail "expected object"
    in
    (match State.of_yojson duplicate_evicted_json with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "duplicate evicted_transition_ids must be rejected");
    let overlap_evicted_json =
      match evicted_json with
      | `Assoc fields ->
        `Assoc
          (List.map
             (function
               | "evicted_transition_ids", `List _ ->
                 "evicted_transition_ids", `List [ `String ooo_r1.transition_id ]
               | kv -> kv)
             fields)
      | _ -> Alcotest.fail "expected object"
    in
    (match State.of_yojson overlap_evicted_json with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "evicted_transition_ids overlapping last_transition must be rejected");
    (* A retirement without a payload cannot authorize removing a new
       pending source under the same operator operation id. *)
    let reuse_keeper = "wal-reapply-evicted-op-id" in
    Persistence.update_result ~base_path ~keeper_name:reuse_keeper (fun _ ->
      queue
        [ stimulus "reuse-src-1" 1.0
        ; stimulus "reuse-src-2" 2.0
        ; stimulus "reuse-src-3" 3.0
        ])
    |> require_ok "seed reuse keeper";
    let reuse_sel1, reuse_sel2, reuse_sel3 =
      match
        Persistence.pending_selections_result ~base_path ~keeper_name:reuse_keeper
        |> require_ok "reuse selections"
      with
      | [ a; b; c ] -> a, b, c
      | other -> Alcotest.failf "expected 3 reuse selections, got %d" (List.length other)
    in
    let cancel_of sel op_id : State.accepted_cancellation =
      { source = sel.State.source
      ; source_incarnation = sel.State.admitted_revision
      ; operator_operation_id = op_id
      ; reason = "eviction reuse check"
      }
    in
    let reuse_r1 =
      match
        Persistence.cancel_pending_accepted_result
          ~base_path ~keeper_name:reuse_keeper ~applied_at:500.0
          ~cancellation:(cancel_of reuse_sel1 "reused-op-1") ()
        |> require_ok "apply T1 with reused-op-1"
      with
      | Persistence.Transition_applied r | Persistence.Transition_already_applied r -> r
      | Persistence.Transition_committed_followup_failed { detail; _ } -> Alcotest.fail detail
    in
    Persistence.project_transition_outbox_entry_result
      ~transition_id:reuse_r1.transition_id
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> false)
      ~base_path ~keeper_name:reuse_keeper
    |> require_ok "project T1";
    let reuse_r2 =
      match
        Persistence.cancel_pending_accepted_result
          ~base_path ~keeper_name:reuse_keeper ~applied_at:501.0
          ~cancellation:(cancel_of reuse_sel2 "reused-op-2") ()
        |> require_ok "apply T2"
      with
      | Persistence.Transition_applied r | Persistence.Transition_already_applied r -> r
      | Persistence.Transition_committed_followup_failed { detail; _ } -> Alcotest.fail detail
    in
    Persistence.project_transition_outbox_entry_result
      ~transition_id:reuse_r2.transition_id
      ~append_before_retire:(fun _ _ -> Ok ())
      ~retain_previous:(fun _ -> false)
      ~base_path ~keeper_name:reuse_keeper
    |> require_ok "project T2 evicting T1";
    let st_evicted =
      Persistence.load_state_result ~base_path ~keeper_name:reuse_keeper
      |> require_ok "load state with evicted T1"
    in
    Alcotest.(check bool) "T1 transition_id is evicted" true
      (State.transition_id_is_evicted reuse_r1.transition_id st_evicted);
    (match
       Persistence.cancel_pending_accepted_result
         ~base_path ~keeper_name:reuse_keeper ~applied_at:502.0
         ~cancellation:(cancel_of reuse_sel3 "reused-op-1") ()
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "evicted operation claimed a new source");
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let restored =
      Persistence.validate_existing_state_read_only_result
        ~base_path ~keeper_name:reuse_keeper
      |> require_ok "read an unchanged queue after refused id reuse"
    in
    Alcotest.(check bool) "no new outbox, removal or revision" true (st_evicted = restored);
    ignore
      (Persistence.cancel_pending_accepted_result
         ~base_path ~keeper_name:reuse_keeper ~applied_at:503.0
         ~cancellation:(cancel_of reuse_sel3 "fresh-op-3") ()
       |> require_ok "the fresh id can cancel the same row");
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let fresh = Persistence.load_state_result ~base_path ~keeper_name:reuse_keeper
      |> require_ok "fresh cancellation survives a restart" in
    Alcotest.(check bool) "new cancellation leaves prior retirement in place" true
      (State.transition_id_is_evicted reuse_r1.transition_id fresh);
    (* Verify cardinality bound on transition_outbox fails closed cleanly. *)
    let rec fill_outbox n st =
      if n >= State.max_transition_outbox_entries
      then st
      else (
        let s = stimulus (Printf.sprintf "cap-src-%d" n) (float_of_int n) in
        let st = State.with_pending (queue [ s ]) st in
        let sel = List.hd (State.pending_selections st) in
        let st, _ =
          State.terminalize_pending_turn_completed
            ~applied_at:(1000.0 +. float_of_int n)
            ~selection:sel
            st
          |> require_ok "fill outbox"
        in
        fill_outbox (n + 1) st)
    in
    let full = fill_outbox 0 State.empty in
    let extra = stimulus "cap-overflow" 9999.0 in
    let full_with_extra = State.with_pending (queue [ extra ]) full in
    let extra_sel = List.hd (State.pending_selections full_with_extra) in
    match
      State.terminalize_pending_turn_completed
        ~applied_at:2000.0
        ~selection:extra_sel
        full_with_extra
    with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "expected transition_outbox capacity error")
;;

let () =
  Alcotest.run
    "keeper pending queue current schema"
    [ ( "registration"
      , [ Alcotest.test_case "a commit before the install reaches the entry" `Quick
            test_registration_sees_a_commit_before_its_install
        ; Alcotest.test_case "publish committed urgency on delivery and replay" `Quick
            test_registered_queue_publishes_committed_priority
        ; Alcotest.test_case "a commit before a restart install reaches the entry" `Quick
            test_restart_registration_sees_a_commit_before_its_install
        ] )
    ; ( "one-shot durability"
      , [ Alcotest.test_case "uncertain rename retries durability" `Quick test_once_uncertain_rename_requires_durability_confirmation
        ; Alcotest.test_case "changed files cross the barrier again" `Quick
            test_once_replay_crosses_the_barrier_again_after_the_files_change
        ; Alcotest.test_case "a transition crosses the barrier again" `Quick
            test_once_replay_crosses_the_barrier_again_after_a_transition
        ; Alcotest.test_case "a raising publication is published by the replay" `Quick
            test_once_replay_publishes_what_a_raising_publication_did_not
        ; Alcotest.test_case "durable enqueue sends its waiting event once" `Quick
            test_durable_enqueue_waiting_event_is_sent_once ] )
    ; ( "state"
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
    ; ( "persistence"
      , [ Alcotest.test_case "durable peek ack restart" `Quick test_durable_peek_ack_restart
        ; Alcotest.test_case "undecodable primary retains WAL; absence recovers"
            `Quick test_undecodable_primary_retains_wal_and_absence_recovers
        ; Alcotest.test_case "dangling primary is not absence"
            `Quick test_dangling_primary_is_not_absence
        ; Alcotest.test_case "primary replacement cannot poison cache"
            `Quick test_primary_replacement_cannot_poison_cache
        ; Alcotest.test_case "classified failures preserve explicit quarantine policy"
            `Quick test_classified_failures_preserve_quarantine_policy
        ; Alcotest.test_case "absence, journal and actual inspection failure stay distinct"
            `Quick test_classified_absence_intent_and_inspection_are_distinct
        ; Alcotest.test_case "locked quarantine preserves a changed snapshot"
            `Quick test_locked_quarantine_preserves_changed_snapshot
        ; Alcotest.test_case "a check beside a live writer reads a moved queue again"
            `Quick test_a_check_beside_a_live_writer_reads_again
        ; Alcotest.test_case "settled validation bounds retries and skips quarantine or unrelated moves"
            `Quick test_settled_validation_bounds_retries_and_skips_unrelated_or_quarantine_failures
        ; Alcotest.test_case "a later journal cannot erase an original read failure"
            `Quick test_a_later_journal_cannot_erase_a_read_failure
        ; Alcotest.test_case
            "checkpoint retention spends the caller snapshot"
            `Quick
            test_checkpoint_retention_spends_the_caller_snapshot
        ; Alcotest.test_case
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
        ; Alcotest.test_case
            "transition WAL observer notifies exactly once"
            `Quick
            test_transition_wal_commit_observer_exactly_once
        ; Alcotest.test_case
            "projected dispositions do not accumulate without an asker"
            `Quick
            test_projected_dispositions_do_not_accumulate_without_an_asker
        ; Alcotest.test_case
            "projected dispositions keep receipts with an asker"
            `Quick
            test_projected_dispositions_keep_receipts_with_an_asker
        ; Alcotest.test_case
            "multi-entry FIFO transition outbox has no HoL deadlock"
            `Quick
            test_multi_entry_fifo_transition_outbox_has_no_hol_deadlock
        ; Alcotest.test_case
            "a reason with control characters survives a stop between the files"
            `Quick
            test_a_reason_with_control_characters_survives_a_stop_between_the_files
        ; Alcotest.test_case
            "multi-entry WAL after evicted receipt and observer compaction never quarantines"
            `Quick
            test_multi_entry_wal_evicted_receipt_and_observer_order
        ] )
      ]
;;
