open Alcotest
module Queue = Keeper_event_queue
module State = Keeper_event_queue_state

let get = function Ok value -> value | Error message -> fail message

let receipt digit : Queue.tool_result_ready =
  { tr_receipt_id = String.make 64 digit
  ; tr_channel = Keeper_continuation_channel.unrouted "batch" }
;;

let admit inputs state =
  get (State.admit_tool_results ~arrived_at:8. ~admitted_at:10. inputs state)
;;

let entries = State.pending_selections

let test_pending_and_transition_index () =
  let a = receipt 'a' and b = receipt 'b' in
  let initial, _ = admit [ a; a; b ] State.empty in
  let first, second =
    match entries initial with
    | [ first; second ] -> first, second
    | _ -> fail "exactly two different arrivals"
  in
  check bool "strict FIFO within the batch" true
    (first.source.payload = Tool_result_ready a && second.source.payload = Tool_result_ready b
     && Int64.compare first.arrival second.arrival < 0);
  let staged, _ =
    get (State.terminalize_pending_turn_completed ~applied_at:11. ~selection:first initial)
  in
  check int "one transition is waiting for publication" 1 (List.length (State.transition_outbox staged));
  let outbox_only, signal = admit [a] staged in
  check bool "a transition awaiting projection cannot open another turn" true
    (outbox_only == staged && not signal.wake_pending && not signal.deferred);
  let low, _ = get (State.reprioritize_pending ~selection:second ~urgency:Low staged) in
  let replay, outcome = admit [ a; b; a; b ] low in
  check bool "both indexes account for the retry" true
    (replay == low && outcome.wake_pending && not outcome.deferred);
  let old = List.hd (entries low) in
  let other = { b with tr_channel = get (Keeper_continuation_channel.keeper ~keeper_name:"next") } in
  let mixed, _ = admit [ a; b; other; other ] low in
  check bool "different routes have different identities" true
    (match entries mixed with
     | [ added; existing ] ->
       added.source.payload = Tool_result_ready other && existing = old
       && existing.source.urgency = Low && added.first_admitted_at = Some 10.
     | _ -> false);
  check bool "a stale selection cannot acknowledge the reprioritized entry" true
    (Result.is_error (State.ack_pending ~selection:second mixed));
  let acked = get (State.ack_pending ~selection:old mixed) in
  check int "the admitted route remains pending" 1 (List.length (entries acked))
;;

let test_partial_capacity_and_recovery () =
  let queue =
    List.init (State.max_pending_entries - 1) (fun i ->
      { Queue.post_id = string_of_int i; urgency = Normal; arrived_at = 1.; payload = Bootstrap })
    |> List.fold_left Queue.enqueue Queue.empty
  in
  let original = State.with_pending queue State.empty in
  let a = receipt 'a' and b = receipt 'b' in
  let full, outcome = admit [ a; a; b ] original in
  check bool "one new arrival fits" true (outcome.wake_pending && outcome.deferred);
  let first = List.hd (entries full) in
  check bool "new immediate input keeps the old lane intact" true
    (first.source.payload = Tool_result_ready a && List.tl (entries full) = entries original);
  let duplicate, result = admit [ a; a ] full in
  check bool "already present even when full" true
    (duplicate == full && result.wake_pending && not result.deferred);
  List.iter (fun inputs ->
    let blocked, result = admit inputs full in
    check bool "the full queue can repair a lost signal anywhere in the retry" true
      (blocked == full && result.deferred && result.wake_pending))
    [ [a; b]; [b; a] ];
  let blocked, result = admit [b] full in
  check bool "an unrelated full queue has nothing to signal" true
    (blocked == full && result.deferred && not result.wake_pending);
  let next = get (State.ack_pending ~selection:first full) in
  let restored, result = admit [ b; b ] next in
  check bool "a later discovery admits exactly the deferred source" true
    (result.wake_pending && not result.deferred
     && (List.hd (entries restored)).source.payload = Tool_result_ready b
     && List.tl (entries restored) = entries original)
;;

let test_single_roundtrip () =
  let a = receipt 'a' in
  let pending, _ = admit [ a ] State.empty in
  let source = (List.hd (entries pending)).source in
  let valid = { source with urgency = Normal } in
  let invalid = { source with payload = Tool_result_ready { a with tr_receipt_id = "invalid" } } in
  List.iter (fun source ->
    let decodes =
      source |> Queue.stimulus_to_yojson |> Queue.stimulus_of_yojson |> Result.is_ok in
    List.iter (fun identity ->
      check bool "single admission agrees with persisted result identity" decodes
        (State.plan_admission identity source State.empty |> Result.is_ok))
      [ State.By_event; State.Unique_post_id ]) [ valid; invalid ]
;;

let test_pending_update () =
  let a = receipt 'a' in
  let pending, _ = admit [ a ] State.empty in
  let original = (List.hd (entries pending)).source in
  let invalid = { original with post_id = "another-result"
    ; payload = Tool_result_ready { a with tr_receipt_id = "invalid" } } in
  let update source =
    State.with_pending_at ~admitted_at:10. (Queue.enqueue (State.pending pending) source) pending
  in
  check bool "public queue update refuses a broken receipt" true
    (Result.is_error (update invalid));
  check bool "an alternate producer post ID is legal" true
    (Result.is_ok (update { invalid with payload = original.payload }))
;;

let test_transfer () =
  let a = receipt 'a' in
  let pending, _ = admit [ a ] State.empty in
  let original = (List.hd (entries pending)).source in
  let project result =
    let transfer : State.accepted_transfer =
      { source = { original with payload = Tool_result_ready result }
      ; source_incarnation = 0L; operator_operation_id = "operator-move"
      ; from_keeper = "owner"; to_keeper = "receiver"
      ; target_trace_id = get (Keeper_id.Trace_id.of_string "receiver-trace") }
    in
    State.project_accepted_transfer ~admitted_at:11. transfer State.empty
  in
  check bool "a valid receipt may move" true (Result.is_ok (project a));
  check bool "neither a receipt nor its projection can retain an invalid ID" true
    (Result.is_error (project { a with tr_receipt_id = "invalid" }))
;;

let test_input_validation () =
  let a = receipt 'a' in
  let refused ~arrived_at ~admitted_at results =
    State.admit_tool_results ~arrived_at ~admitted_at results State.empty |> Result.is_error
  in
  check bool "no prefix from a malformed batch" true
    (refused ~arrived_at:1. ~admitted_at:1. [a; { a with tr_receipt_id = "invalid" }]);
  check bool "finite arrival" true (refused ~arrived_at:nan ~admitted_at:1. [a]);
  check bool "finite admission" true (refused ~arrived_at:1. ~admitted_at:infinity [a])
;;

let () =
  run "Keeper tool result batch"
    [ "admission",
      [ test_case "pending, outbox and changed priority" `Quick test_pending_and_transition_index
      ; test_case "full, partial and replay" `Quick test_partial_capacity_and_recovery
      ; test_case "single result wire contract" `Quick test_single_roundtrip
      ; test_case "pending queue replacement" `Quick test_pending_update
      ; test_case "transfer projection" `Quick test_transfer
      ; test_case "malformed input" `Quick test_input_validation
      ] ]
