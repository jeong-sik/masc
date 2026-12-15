module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Queue = Keeper_event_queue_persistence

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let check label = Alcotest.(check bool) label true

let completion : Q.fork_completion =
  { fk_id = String.make 64 '1'; fk_receipt = String.make 64 'a'
  ; fk_channel = ok (Keeper_continuation_channel.dashboard ~thread_id:"review") }

let stimulus c : Q.stimulus =
  { post_id = Q.fork_completion_post_id c; arrived_at = 1.; urgency = Immediate
  ; payload = Fork_completed c }

let insert source state =
  match ok (State.plan_admission Unique_post_id source state) with
  | Accounted_for -> Alcotest.fail "unexpected replay"
  | Admit admit -> ok (admit ~admitted_at:2.)
;;

let roundtrip () =
  let source = stimulus completion in
  let state = insert source State.empty |> State.to_yojson |> State.of_yojson |> ok in
  let selection =
    match State.pending_selections state with
    | [selection] -> selection
    | _ -> Alcotest.fail "expected one completion"
  in
  check "completion survived restart" (selection.source = source);
  check "continued original conversation"
    (Q.continuation_channel_of_payload selection.source.payload = Some completion.fk_channel);
  (match ok (State.plan_admission Unique_post_id {source with arrived_at=3.} state) with
   | Accounted_for -> ()
   | Admit _ -> Alcotest.fail "replay made a second pocket");
  let reprioritized = insert {source with urgency=Low} State.empty in
  (match ok (State.plan_admission Unique_post_id source reprioritized) with
   | Accounted_for -> ()
   | Admit _ -> Alcotest.fail "priority change split one receipt");
  let other = {completion with fk_channel = Keeper_continuation_channel.unrouted "changed"} in
  check "changed destination conflicts"
    (Result.is_error (State.plan_admission Unique_post_id (stimulus other) state));
  let transfer : State.accepted_transfer =
    { source; source_incarnation = selection.admitted_revision
    ; operator_operation_id = "move-to-editor"; from_keeper = "author"; to_keeper = "editor"
    ; target_trace_id = ok (Keeper_id.Trace_id.of_string "editor-trace") }
  in
  check "original cannot leave its owner"
    (Result.is_error (State.transfer_pending_accepted ~applied_at:4. ~transfer state));
  check "other owner cannot import the pocket"
    (Result.is_error (State.project_accepted_transfer ~admitted_at:4. transfer State.empty));
  let next = ok (State.ack_pending ~selection state) in
  check "result consumed" (State.pending_selections next = [])
;;

let reject_mismatch () =
  let malformed = stimulus {completion with fk_receipt = "incomplete"} in
  let changed = { (stimulus completion) with post_id = "other" } in
  List.iter (fun s ->
    check "writer declined malformed reference"
      (Result.is_error (State.plan_admission Unique_post_id s State.empty));
    check "reader declined malformed reference"
      (Result.is_error (Q.stimulus_of_yojson (Q.stimulus_to_yojson s))))
    [malformed; changed]
;;

let rec remove_tree path =
  match Unix.lstat path with
  | {Unix.st_kind=Unix.S_DIR; _} ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let admission () =
  let base_path = Filename.temp_dir "fork-intake" "" in
  let keeper_name = "author" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    let enqueue ?(seen=Ok false) claim source =
      Queue.enqueue_or_claim_once_result ~base_path ~keeper_name ~claim
        ~already_delivered:(fun () -> seen) ~after_commit:ignore source
    in
    let source = { (stimulus completion) with post_id = "patchbay:event"
      ; payload = Q.Patchbay_event
          { pe_event_id = "event"; pe_sentence = "question"; pe_outcome = None
          ; pe_operator_authority = false; pe_cue = None } } in
    let pending () =
      ok (Queue.load_state_result ~base_path ~keeper_name) |> State.pending_selections in
    let no_claim () = Alcotest.fail "claimed an already held event" in
    check "missing ledger is not absence"
      (Result.is_error (enqueue ~seen:(Error "unreadable") no_claim source));
    check "existing terminal wins"
      (ok (enqueue ~seen:(Ok true) no_claim source) = Either.Left Already_present);
    check "failed claim keeps source with producer"
      (Result.is_error (enqueue (fun () -> Error "uncertain") source));
    check "no partial queue entry" (pending () = []);
    check "durable fork wins"
      (ok (enqueue (fun () -> Ok (Some "fork-ref")) source) = Either.Right "fork-ref");
    check "no duplicate in owner queue" (pending () = []);
    let regular = {source with post_id = "patchbay:other"; payload = Q.Bootstrap} in
    check "unclaimed source goes to owner"
      (ok (enqueue (fun () -> Ok None) regular) = Either.Left Enqueued);
    check "pending beats a subsequent claim"
      (ok (enqueue no_claim regular) = Either.Left Already_present);
    check "one enqueued" (List.length (pending ()) = 1))
;;

let () =
  let case label run = Alcotest.test_case label `Quick run in
  Alcotest.run "Keeper fork delivery"
    [ "queue", [case "receipt, restart, ownership and consumption" roundtrip;
                case "mismatched or malformed receipt" reject_mismatch;
                case "only the unclaimed source can be forked" admission] ]
;;
