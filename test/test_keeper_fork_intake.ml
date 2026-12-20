module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Queue = Keeper_event_queue_persistence

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let check label = Alcotest.(check bool) label true

let completion : Q.fork_completion =
  { fk_id = String.make 64 '1'; fk_receipt = String.make 64 'a'
  ; fk_channel = ok (Keeper_continuation_channel.dashboard ~thread_id:"review") }

let stimulus c : Q.stimulus =
  { post_id = Q.fork_completion_post_id c; arrived_at = 1.; urgency = Normal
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
          { pe_event_id = "event"; pe_sentence = "question"; pe_operator_summary = None; pe_outcome = None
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

let conflicting_snapshot () =
  let first = stimulus completion in
  let second = stimulus {completion with fk_receipt=String.make 64 'b'} in
  let pending state sources =
    State.with_pending (List.fold_left Q.enqueue Q.empty sources) state in
  let malformed state =
    check "conflicting fork admissions cannot be recovered as separate work"
      (Result.is_error (State.of_yojson (State.to_yojson state))) in
  malformed (pending State.empty [first;second]);
  malformed (pending State.empty [first;{first with urgency=Low}]);
  let live = insert first State.empty in
  let selection = List.hd (State.pending_selections live) in
  let outbox,_ = ok (State.terminalize_pending_turn_completed ~applied_at:3. ~selection live) in
  malformed (pending outbox [second])
;;

let served_in_turn () =
  let event id urgency : Q.stimulus =
    { post_id=id;urgency;arrived_at=0.;payload=Bootstrap } in
  let normal = event "current-goal" Normal and low = event "other-goal" Low in
  let initial = State.empty |> insert normal |> insert low in
  let take digest state =
    let pocket = stimulus {completion with fk_id=String.make 64 digest} in
    let state = insert pocket state in
    let selection = List.hd (State.intake_ordered_selections state) in
    selection.source,ok (State.ack_pending ~selection state) in
  let one,next = take '1' initial in
  let two,next = take '2' next in
  let three,_ = take '3' next in
  check "existing work remains first" (one = normal);
  check "non-immediate alternation remains in effect" (two = low);
  check "first completed pocket keeps its place" (three = stimulus completion)
;;

let with_queue f () =
  let base_path = Filename.temp_dir "fork-handoff" "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path)
    (fun () -> f ~base_path ~keeper_name:"author")
;;

let unavailable_receipt ~base_path ~keeper_name =
  let source = stimulus completion in
  let add () = Queue.enqueue_stimulus_if_absent_result ~base_path ~keeper_name source in
  check "admitted" (ok (add ()) = Enqueued);
  let selections = ok (Queue.load_state_result ~base_path ~keeper_name) |> State.pending_selections in
  let selection = List.hd selections in
  ignore (ok (Queue.terminalize_pending_turn_completed_result ~base_path ~keeper_name
    ~applied_at:3. ~selection ()));
  let owner = Queue.resolve_owner_identity ~base_path ~keeper_name
    |> Result.map_error Queue.owner_identity_error_to_string |> ok in
  let path = Queue.For_testing.fork_receipt_path owner ~id:completion.fk_id in
  let projected = ref 0 in
  let append_before_retire _ _ = incr projected;Ok () in
  let project () = Queue.project_transition_outbox_result ~base_path ~keeper_name
      ~append_before_retire ~retain_previous:(fun _ -> false) in
  Unix.mkdir path 0o700;
  check "unreadable receipt refuses retirement" (Result.is_error (project ()));
  check "no ledger append before receipt" (!projected = 0);
  check "outbox still owns delivery" (ok (add ()) = Already_present);
  Unix.rmdir path;
  ok (project ());
  check "retry confirms the only projection" (!projected = 1);
  check "receipt also protects by-event admission" (ok (add ()) = Already_present);
  Out_channel.with_open_bin path (fun channel -> output_string channel "conflicting digest");
  check "conflicting evidence cannot authorize retry" (Result.is_error (add ()))
;;

let retired mode ~base_path ~keeper_name =
  let seen () = Alcotest.fail "must not ask a date-partitioned ledger about a fork" in
  let add source =
    Queue.enqueue_stimulus_once_result ~already_delivered:seen ~base_path ~keeper_name source in
  let pending () = ok (Queue.load_state_result ~base_path ~keeper_name)
      |> State.pending_selections in
  let only () = match pending () with
    | [entry] -> entry
    | _ -> Alcotest.fail "expected one queued result" in
  let source = {(stimulus completion) with urgency=Low;arrived_at=172801.} in
  check "fresh" (ok (add source) = Enqueued);
  let selection = only () in
  let before = State.pending (ok (Queue.load_state_result ~base_path ~keeper_name)) in
  let conflicting () = add (stimulus {completion with fk_receipt=String.make 64 'c'}) in
  check "pending identity cannot split" (Result.is_error (conflicting ()));
  let ack () = ok (Queue.ack_pending_result ~base_path ~keeper_name ~selection ()) in
  let project () =
    let append_before_retire _ _ = Ok () in
    let retain_previous _ = false in
    ok (Queue.project_transition_outbox_result ~append_before_retire ~retain_previous
          ~base_path ~keeper_name) in
  let terminal selection =
    ignore (ok (Queue.terminalize_pending_turn_completed_result ~base_path ~keeper_name
        ~applied_at:17. ~selection ()));
    if selection.source.post_id = source.post_id then
      check "outbox identity cannot split" (Result.is_error (conflicting ()));
    project () in
  (match mode with
   | `Direct -> ack ()
   | `Guarded ->
     let withhold () = Ok (None : string option) in
     check "guarded ACK" (ok (Queue.ack_pending_unless_result ~base_path ~keeper_name
         ~selection ~withhold ()) = Ack_committed)
   | `Interrupted ->
     let before_write () = failwith "interrupted before the queue snapshot" in
     check "snapshot failed" (Result.is_error (Queue.For_testing.ack_pending_with_before_write
           ~before_write ~base_path ~keeper_name ~selection ()));
     check "pending stays authoritative" (only () = selection);
     check "pending and receipt do not duplicate" (ok (add source) = Already_present);
     ack ()
   | `Projected ->
     terminal selection;
     let other = stimulus {completion with fk_id=String.make 64 '2'} in
     check "unrelated handoff" (ok (add other) = Enqueued);
     terminal (only ()));
  Queue.For_testing.reset_snapshot_cache_for_testing ();
  check "after consumption" (pending () = []);
  check "priority and clock rollback cannot duplicate a delivery"
    (ok (add (stimulus completion)) = Already_present);
  check "whole queue replacement cannot restore a retired source"
    (Result.is_error (Queue.update_result ~base_path ~keeper_name (fun _ -> before)));
  check "a replay keeps the queue empty" (pending () = []);
  let changed = {completion with fk_channel=Keeper_continuation_channel.unrouted "changed"} in
  check "cannot redirect consumed result" (Result.is_error (add (stimulus changed)));
  check "cannot substitute a result under this id"
    (Result.is_error (add (stimulus {completion with fk_receipt=String.make 64 'b'})));
  check "other owner has no commitment"
    (ok (Queue.enqueue_stimulus_once_result ~already_delivered:seen
           ~base_path ~keeper_name:"other" source) = Enqueued)
;;

let schedules_and_forks ~base_path ~keeper_name =
  let result = stimulus completion in
  let wake : Q.stimulus =
    { post_id="scheduled"; urgency=Normal; arrived_at=1.
    ; payload=Schedule_due
        { occurrence_id="scheduled"; schedule_id="daily"; schedule_instance_id="today"
        ; due_at=1.; payload_digest="wake"; message="check"; title=None; result_delivery=None } } in
  let ordinary = Queue.enqueue_stimulus_if_absent_result ~base_path ~keeper_name in
  let once row = Queue.enqueue_stimulus_once_result ~base_path ~keeper_name
      ~already_delivered:(fun () -> Ok false) row in
  let replace = Queue.update_result ~base_path ~keeper_name in
  let pending () =
    Queue.For_testing.reset_snapshot_cache_for_testing ();
    ok (Queue.pending_selections_result ~base_path ~keeper_name) in
  let row source = List.find (fun (e : State.pending_selection) -> e.source = source) (pending ()) in
  let bodies () = List.map (fun (e : State.pending_selection) -> e.source) (pending ()) in
  check "scheduled admission" (ok (once wake) = Enqueued);
  let first = row wake in
  check "ordinary insertion cannot inject a fork through a queue callback"
    (Result.is_error (replace (fun q -> Q.enqueue q result)));
  check "fork arrives beside the schedule" (ok (ordinary result) = Enqueued);
  check "a queue callback cannot discard its schedule"
    (Result.is_error (replace (fun _ -> Q.enqueue Q.empty result)));
  check "both survived rejection" (row wake = first && (row result).source = result);
  ok (replace (fun _ -> Q.enqueue Q.empty wake));
  check "removing only the fork preserved the scheduled admission" (pending () = [first]);
  check "the ordinary path sees the consumed fork" (ok (ordinary result) = Already_present);
  check "the one-shot path sees the consumed fork" (ok (once result) = Already_present);
  check "a replacement still cannot restore it"
    (Result.is_error (replace (fun q -> Q.enqueue q result)));
  ignore (ok (Queue.terminalize_pending_turn_completed_result
    ~base_path ~keeper_name ~applied_at:3. ~selection:first ()));
  ok (Queue.project_transition_outbox_result ~append_before_retire:(fun _ _ -> Ok ())
        ~retain_previous:(fun _ -> false) ~base_path ~keeper_name);
  check "the completed wake cannot be inserted" (Result.is_error (ordinary wake));
  check "one-shot insertion checks the same schedule history" (Result.is_error (once wake));
  check "the callback cannot restore a completed wake"
    (Result.is_error (replace (fun q -> Q.enqueue q wake)));
  let claim_called = ref false in
  let claim row = Queue.enqueue_or_claim_once_result ~base_path ~keeper_name
    ~already_delivered:(fun () -> Ok false) ~claim:(fun () -> claim_called := true; Ok (Some ()))
    ~after_commit:ignore row in
  check "a consumed fork never reaches a second claimant"
    (ok (claim result) = Either.Left Already_present && not !claim_called);
  check "a completed schedule cannot be claimed outside the queue"
    (Result.is_error (claim wake) && not !claim_called);
  check "all retired work stays out of the queue" (bodies () = []);
  let next = stimulus {completion with fk_id=String.make 64 '2'} in
  check "a different fork can still arrive" (ok (once next) = Enqueued && bodies () = [next])
;;

let () =
  let case label run = Alcotest.test_case label `Quick run in
  Alcotest.run "Keeper fork delivery"
    [ "queue", [case "receipt, restart, ownership and consumption" roundtrip;
                case "mismatched or malformed receipt" reject_mismatch;
                case "only the unclaimed source can be forked" admission;
                case "conflicting snapshot" conflicting_snapshot;
                case "regular work is not starved by results" served_in_turn];
      "receipt", [case "shared queue with a scheduled wake" (with_queue schedules_and_forks);
                  case "unreadable receipt then recovery" (with_queue unavailable_receipt);
                  case "direct ACK" (with_queue (retired `Direct));
                  case "guarded ACK" (with_queue (retired `Guarded));
                  case "interrupted strict write" (with_queue (retired `Interrupted));
                  case "projected and replaced across clock rollback" (with_queue (retired `Projected))] ]
;;
