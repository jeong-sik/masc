open Alcotest

module Q = Keeper_event_queue
module S = Keeper_event_queue_state

let ok = function Ok x -> x | Error msg -> fail msg
let refuses label r = check bool label true (Result.is_error r)

let board updated_at content_updated_at : Q.stimulus =
  { post_id = "board"; urgency = Normal; arrived_at = 1.
  ; payload = Board_signal
      {kind = Post_updated {content_updated_at}; updated_at = Some updated_at
      ; title = "change"; content = "same"; author = "someone"
      ; hearth = None; audience = Audience_discoverable} }

let wake due_at : Q.stimulus =
  {post_id = "wake"; urgency = Normal; arrived_at = 1.
  ; payload = Schedule_due
      {occurrence_id = "wake"; schedule_instance_id = "instance"
      ; schedule_id = "schedule"; due_at; title = None; message = "wake"
      ; payload_digest = "digest"; result_delivery = None}}

let event at : Q.stimulus =
  {post_id = "post"; payload = Bootstrap; urgency = Normal; arrived_at = at}

let seed source = S.with_pending (Q.enqueue Q.empty source) S.empty
let one state = match S.pending_selections state with
  | [row] -> row
  | _ -> fail "expected one pending entry"

let project state =
  let entry = List.hd (S.transition_outbox state) in
  ok (S.mark_transition_projected ~transition_id:entry.receipt.transition_id
        ~retain_previous:(fun _ -> true) state)

let source_pair make =
  let source = make 0. and other = make (-0.) in
  check bool "numeric equality" true (source = other);
  check bool "distinct source addresses" false
    (Agent_core_sha256.equal (S.source_snapshot_ref source) (S.source_snapshot_ref other));
  source, other

let replay make () =
  let source, other = source_pair make in
  let initial = seed source in
  let selected = one initial in
  let request : S.accepted_cancellation =
    {source; source_incarnation = selected.admitted_revision
    ; operator_operation_id = "cancel"; reason = "removed"} in
  let staged, _ = ok (S.cancel_pending_accepted ~applied_at:5. ~cancellation:request initial) in
  let full = project staged in
  let next = S.with_pending (Q.enqueue Q.empty (event 2.)) full in
  let displaced, _ = ok (S.terminalize_pending_turn_completed
      ~applied_at:6. ~selection:(one next) next) in
  let compact = project displaced in
  List.iter (fun state ->
    let replay = S.accepted_pending_cancellation_replay in
    check bool "exact replay" true (Option.is_some (ok (replay request state)));
    refuses "another address cannot replay" (replay {request with source=other} state))
    [compact; full; staged];
  refuses "changed pending selection" (S.validate_pending_selection
    ~selection:{selected with source = other} initial);
  let changed = S.with_pending (Q.enqueue Q.empty other) initial in
  check bool "new arrival keeps its bytes" true
    (Agent_core_sha256.equal (S.source_snapshot_ref (one changed).source) (S.source_snapshot_ref other));
  check bool "new arrival gets its own slot" false (S.same_entry selected (one changed))

(* The HTTP retry and writer now share their projection. Independently
   encode the v1 commitment here so a coordinated change cannot silently
   strand cancellations already in the on-disk ledger. *)
let cancellation_projection () =
  let module Replay = Keeper_event_queue_cancellation_replay in
  let source, different_clock = source_pair (board 2.) in
  let state = seed source in
  let source_incarnation = (one state).admitted_revision in
  let operator_operation_id = "cancel-projection" and reason = "중복 \"entry\" removed" in
  let cancellation : S.accepted_cancellation =
    { source; source_incarnation; operator_operation_id; reason }
  in
  let staged, _ = ok (S.cancel_pending_accepted ~applied_at:5. ~cancellation state) in
  let receipt = (List.hd (S.transition_outbox staged)).receipt in
  let projected = S.durable_of_projected_receipt receipt in
  let witness =
    match S.durable_disposition_to_yojson projected |> Yojson.Safe.to_string
          |> Yojson.Safe.from_string |> S.durable_disposition_of_yojson |> ok with
    | Projected_witness row -> row
    | Current_receipt _ -> fail "expected the compact receipt"
  in
  let source_ref = Agent_core_sha256.to_hex (S.source_snapshot_ref source) in
  let digest bytes = Agent_core_sha256.(digest_string bytes |> to_hex) in
  let transition_ref =
    `Assoc [ "schema", `String "keeper.event_queue.transition_ref.v1"
           ; "kind", `String "cancel"
           ; "source_ref", `String source_ref
           ; "source_incarnation", `Intlit (Int64.to_string source_incarnation)
           ; "operator_operation_id", `String operator_operation_id
           ; "reason", `String reason ]
    |> Yojson.Safe.to_string |> digest
  in
  check string "v1 transition" transition_ref witness.transition_ref;
  (match witness.kind with
   | Projected_cancel { reason_ref } ->
     check string "v1 reason" (digest ("keeper.event_queue.cancel_reason.v1\000" ^ reason)) reason_ref
   | _ -> fail "the cancellation changed kind");
  let assert_request label expected (row : S.accepted_cancellation) =
    let candidate =
      Replay.request ~operator_operation_id:row.operator_operation_id
        ~source_ref:(S.source_snapshot_ref row.source) ~source_incarnation:row.source_incarnation
        ~reason:row.reason
    in
    check bool (label ^ " in full") expected (Replay.current candidate cancellation);
    check bool (label ^ " after compaction and reload") expected (Replay.compact candidate witness)
  in
  assert_request "original" true cancellation;
  assert_request "operation" false { cancellation with operator_operation_id = "second" };
  assert_request "clock" false { cancellation with source = different_clock };
  assert_request "incarnation" false { cancellation with source_incarnation = Int64.succ source_incarnation };
  assert_request "reason" false { cancellation with reason = reason ^ "!" }

let crossed_wal () =
  let source, other = source_pair event in
  let initial = seed source in
  let staged, _ = ok (S.terminalize_pending_turn_completed
      ~applied_at:5. ~selection:(one initial) initial) in
  let entry = List.hd (S.transition_outbox staged) in
  let changed = {entry with stimuli = [other]} in
  refuses "outbox codec checks exact source"
    (S.outbox_entry_of_yojson (S.outbox_entry_to_yojson changed));
  refuses "WAL does not match its own receipt" (S.replay_transition_outbox_entry changed initial);
  refuses "checkpoint does not authorize conflicting WAL" (S.replay_transition_outbox_entry changed staged);
  refuses "projected receipt cannot cover conflicting WAL"
    (S.replay_transition_outbox_entry changed (project staged));
  let projected = project staged in
  check bool "replay of projected WAL is stable" true
    (projected = ok (S.replay_transition_outbox_entry entry projected));
  let receipt = match entry.receipt.transition with
    | Ack_source_terminal a ->
      {entry.receipt with transition=Ack_source_terminal {a with source=other}}
    | Transfer_accepted _ | Cancel_accepted _ -> fail "expected ACK" in
  check bool "not the projected receipt" false
    (S.transition_receipt_is_projected receipt (project staged))

let destination () =
  let source, other = source_pair wake in
  let move : S.accepted_transfer =
    {source; source_incarnation = 5L; operator_operation_id="move"
    ; from_keeper="sender"; to_keeper="receiver"
    ; target_trace_id=ok (Keeper_id.Trace_id.of_string "target")} in
  let bound, _ = ok (S.project_accepted_transfer move S.empty) in
  let changed = {move with source=other} in
  let again, verdict = ok (S.project_accepted_transfer move bound) in
  check bool "exact transfer is stable" true (bound = again && verdict = S.Transfer_already_projected);
  refuses "other binding cannot replay" (S.project_accepted_transfer changed bound);
  refuses "other source cannot attach" (S.project_accepted_transfer changed (seed source));
  refuses "schedule cannot recover the other due time"
    (Masc.Keeper_schedule_input.verify_source ~expected:other (S.Full_source source))

let nonfinite () =
  let damaged = board nan 0. in
  let move : S.accepted_transfer =
    {source=damaged; source_incarnation=0L; operator_operation_id="move"
    ; from_keeper="sender"; to_keeper="receiver"
    ; target_trace_id=ok (Keeper_id.Trace_id.of_string "target")} in
  refuses "a nonfinite transfer cannot create the first binding"
    (S.project_accepted_transfer move S.empty);
  let state = seed damaged in
  let retained = S.with_pending (Q.enqueue Q.empty damaged) state in
  check bool "damaged entry retained during reconciliation" true
    (S.same_entry (one state) (one retained));
  refuses "damaged entry cannot be selected"
    (S.validate_pending_selection ~selection:(one retained) retained)

let malformed_previous () =
  let source = wake 1. in
  let initial = seed source in
  let cancellation : S.accepted_cancellation =
    {source; source_incarnation=(one initial).admitted_revision
    ; operator_operation_id="cancel"; reason="retired"} in
  let staged, _ = ok (S.cancel_pending_accepted ~applied_at:5. ~cancellation initial) in
  let full = project staged in
  let previous = Option.get (S.last_transition full) in
  (* The due time is absent from a compact witness. Preserve the old
     evidence for repair if the full record has an invalid nested clock. *)
  let damaged = {cancellation with source=wake infinity} in
  let receipt = {previous with transition = Cancel_accepted damaged} in
  let fields = S.to_yojson full |> Yojson.Safe.Util.to_assoc in
  let full = ok (S.of_yojson (`Assoc (
      ("last_transition", S.transition_receipt_to_yojson receipt)
      :: List.remove_assoc "last_transition" fields))) in
  let module Replay = Keeper_event_queue_cancellation_replay in
  let request = Replay.request ~operator_operation_id:damaged.operator_operation_id
      ~source_ref:(S.source_snapshot_ref damaged.source)
      ~source_incarnation:damaged.source_incarnation ~reason:damaged.reason in
  check bool "a damaged current cancellation cannot authenticate a retry" false
    (Replay.current request damaged);
  let next = S.with_pending (Q.enqueue Q.empty (event 2.)) full in
  let pending, _ = ok (S.terminalize_pending_turn_completed
      ~applied_at:6. ~selection:(one next) next) in
  let entry = List.hd (S.transition_outbox pending) in
  refuses "compaction would hide a nonfinite source"
    (S.mark_transition_projected ~transition_id:entry.receipt.transition_id
       ~retain_previous:(fun _ -> true) pending);
  let witness = match S.durable_of_projected_receipt receipt with
    | Projected_witness w -> w
    | Current_receipt _ -> fail "expected witness" in
  check bool "a damaged transfer or cancellation cannot authenticate a witness" false
    (Keeper_event_queue_operation_owner.matches_witness witness receipt)

let compact (source : Q.stimulus) : S.schedule_occurrence_source =
  Compact_source {post_id=source.post_id; urgency=source.urgency; arrived_at=source.arrived_at
                 ; source_ref=Agent_core_sha256.to_hex (S.source_snapshot_ref source)}

let schedule_identity () =
  let verify = Masc.Keeper_schedule_input.verify_source in
  let check_both source =
    List.iter (fun evidence ->
      refuses "invalid due time" (verify ~expected:source evidence))
      [S.Full_source source; compact source]
  in
  List.iter (fun time -> check_both (wake time)) [infinity; neg_infinity; nan];
  let source = wake (-0.) in
  let expected = {source with arrived_at=infinity; urgency=Low} in
  List.iter (fun evidence ->
    let restored = ok (verify ~expected evidence) in
    check bool "queue owns arrival and priority" true (Keeper_event_queue_time.exact source restored))
    [S.Full_source source; compact source]

let schedule_roundtrip () =
  let resolve source =
    (* Restore an existing target binding. Only the compact addresses
       remain for the forward and return at this Keeper. *)
    let transfer : S.accepted_transfer =
      {source; source_incarnation=2L; operator_operation_id="return"
      ; from_keeper="sender"; to_keeper="receiver"
      ; target_trace_id=ok (Keeper_id.Trace_id.of_string "receiver-trace")} in
    let receipt : S.transition_receipt =
      {transition_id="pending-transfer:return"; event_id="keeper-event-queue-transition:pending-transfer:return"
      ; applied_at=5.; transition=Transfer_accepted transfer} in
    let wire = S.transition_receipt_to_yojson receipt |> Yojson.Safe.Util.member "transition" in
    let fields = S.to_yojson S.empty |> Yojson.Safe.Util.to_assoc in
    let key = "accepted_transfer_projections" in
    let state = ok (S.of_yojson (`Assoc ((key, `List [wire]) :: List.remove_assoc key fields))) in
    let row occurrence_incarnation occurrence_state : S.schedule_occurrence =
      {occurrence_id=source.post_id; occurrence_incarnation; occurrence_state
      ; occurrence_source=compact source} in
    let forward = row 1L (Occurrence_transferred_to "sender") in
    let terminal = row 3L (Occurrence_completed Terminal_evidence_recorded) in
    let base_path = Filename.temp_dir "schedule-generation" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
      Keeper_schedule_generation.resolve ~base_path ~keeper_name:"receiver" ~state
        [forward; terminal] None)
  in
  refuses "the sending record alone cannot date a return" (resolve (wake 1.));
  refuses "a damaged return cannot authorize the generation change" (resolve (wake infinity))

let () =
  run "event queue snapshot identity"
    [ "replay",
      [ test_case "cancellation projection across reload" `Quick cancellation_projection
      ; test_case "arrival" `Quick (replay event)
      ; test_case "schedule due" `Quick (replay wake)
      ; test_case "Board update" `Quick (replay (fun t -> board t 2.))
      ; test_case "Board content" `Quick (replay (board 2.)) ]
    ; "ownership",
      [ test_case "WAL source, outbox and projection" `Quick crossed_wal
      ; test_case "target transfer and schedule wake" `Quick destination
      ; test_case "damaged entry retention and transfer" `Quick nonfinite
      ; test_case "bad due time before compaction" `Quick malformed_previous
      ; test_case "scheduled source in full and compact forms" `Quick schedule_identity
      ; test_case "schedule after a return transfer" `Quick schedule_roundtrip ] ]
