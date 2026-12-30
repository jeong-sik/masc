open Alcotest
module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution
module Scope = Keeper_execution_scope_id

let ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
let string_ok = function Ok value -> value | Error error -> fail error
let semantic_ok = function Ok value -> value | Error error -> fail (Keeper_chat_execution_record.semantic_error_to_string error)
let rejected = function Error _ -> () | Ok _ -> fail "invalid continuation was accepted"
let operation_id = Operation.Operation_id.of_string "direct-runtime-continuation" |> string_ok
let source = `Assoc ["channel", `String "dashboard"; "thread_id", `String "keeper:writer"]
let input = `Assoc ["message", `String "Finish the original PDF task";
  "turn_instructions", `String "Preserve task criteria";
  "attachments", `List [`Assoc ["id", `String "original-reference"; "mime_type", `String "application/pdf"]]]
let input = match Operation.canonical_json input with
  | Ok input -> input | Error _ -> fail "invalid canonical input fixture"
let checkpoint bytes =
  let trace_id = Keeper_id.Trace_id.of_string "direct-runtime-trace" |> string_ok in
  match Keeper_checkpoint_ref.of_persisted ~trace_id ~turn_count:3 ~sha256:(Agent_core_sha256.digest_string bytes) with
  | Ok value -> value | Error _ -> fail "invalid checkpoint fixture"
let continuation ?(bytes = "original input and three completed tool results") () =
  Semantic.runtime_retry ~not_before:None ~checkpoint:(checkpoint bytes) ~assignment_id:"direct-assignment"
    ~failed_runtime_id:"rate-limited-runtime" ~next_runtime_id:"alternate-runtime"
    ~later_runtime_ids:["final-runtime"] |> string_ok
let with_path f =
  let root = Filename.temp_dir "direct-continuation-" "" in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.For_testing.clear_commit_fault (); Fs_compat.remove_tree root)
    (fun () -> f (Filename.concat root Keeper_chat_operation_store.database_file))
let with_open path f =
  let store = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> ok) (fun () -> f store)
let current store = match Keeper_chat_operation_store.get store operation_id |> ok with
  | Some value -> value | None -> fail "operation disappeared"
let claim store = match Keeper_chat_operation_queue.claim_next store ~now:11. |> ok with
  | Some operation -> operation | None -> fail "original operation was not queued"
let admitted store =
  ignore (Keeper_chat_operation_queue.submit store ~now:10. ~operation_id ~source ~input |> ok);
  claim store
let defer store (operation : Operation.t) continuation =
  Keeper_chat_retry_wait.defer_direct_runtime_retry store ~now:12. ~operation_id
    ~execution_digest:operation.execution_digest ~continuation
let execution store =
  match Keeper_chat_execution_record.semantic_get store (Scope.direct_operation operation_id) |> semantic_ok with
  | Some value -> value | None -> fail "semantic continuation disappeared"
let assert_bound store expected =
  match Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id |> ok with
  | Some observed -> check bool "exact checkpoint and frozen suffix" true (Semantic.equal_runtime_retry expected observed)
  | None -> fail "checkpointed runtime continuation disappeared"

let test_same_operation_survives_and_completes () = with_path (fun path ->
  let retry = continuation () in
  let admission_digest = with_open path (fun store ->
    let original = admitted store in
    let queued = defer store original retry |> ok in
    check bool "same operation queued" true (queued.state = Operation.Queued);
    check bool "original input retained" true (queued.input = original.input);
    check bool "channel and thread retained" true (queued.source = original.source);
    check string "same execution digest" original.execution_digest queued.execution_digest;
    assert_bound store retry;
    original.admission_digest) in
  with_open path (fun store ->
    check int "queued continuation is not interrupted" 0 (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:20. |> ok));
    let claimed = claim store in
    check string "same admission identity" admission_digest claimed.admission_digest;
    check bool "attachments and instructions intact" true (claimed.input = Some input);
    assert_bound store retry;
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:21. ~operation_id ~observed:retry |> ok;
    let complete = Keeper_chat_operation_settlement.succeed_running store ~now:22. ~operation_id ~outcome_ref:"alternate-runtime-result" |> ok in
    check bool "completed original operation" true (match complete.state with Operation.Succeeded _ -> true | _ -> false);
    check bool "semantic completion committed with operation" true ((execution store).phase = Semantic.Settled {terminal=Semantic.Completed; unbound_approvals=[]});
    check bool "terminal body released" true ((execution store).input = None)))

let test_restart_after_claim_requires_exact_checkpoint () = with_path (fun path ->
  let retry = continuation () in
  with_open path (fun store ->
    let original = admitted store in
    ignore (defer store original retry |> ok);
    ignore (claim store));
  with_open path (fun store ->
    check int "typed pending retry is restored, not terminalized" 0 (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:20. |> ok));
    check bool "same operation requeued" true ((current store).state = Operation.Queued);
    ignore (claim store);
    rejected (Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:21. ~operation_id
      ~observed:(continuation ~bytes:"another checkpoint" ()));
    assert_bound store retry;
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:22. ~operation_id ~observed:retry |> ok))

(* The run that took the retry up is gone, and with it what the retry pointed
   to: the request starts from its input. When the new run stalls, it may do so
   once more. *)
let test_a_cut_retry_starts_from_its_input () = with_path (fun path ->
  with_open path (fun store ->
    let original = admitted store in
    let retry = continuation () in
    ignore (defer store original retry |> ok);
    ignore (claim store);
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:13. ~operation_id ~observed:retry |> ok);
  with_open path (fun store ->
    check int "the restart fails nothing" 0 (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:20. |> ok));
    let again = claim store in
    check bool "the run takes the admitted input" true (again.input = Some input);
    check bool "no retry is left to take up" true
      ((Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id |> ok) = None);
    let restart = Semantic.input_restart ~attempt:1 ~earliest_start:30. |> string_ok in
    ignore (Keeper_chat_retry_wait.defer_direct_input_restart store ~now:22. ~operation_id
      ~execution_digest:again.execution_digest ~restart |> ok);
    let once_more = Keeper_chat_operation_queue.claim_next store ~now:30. |> ok |> Option.get in
    check bool "the stalled run takes the same input" true (once_more.input = Some input);
    check bool "the claim takes the restart up" true
      (Option.is_some (Keeper_chat_retry_wait.begin_direct_input_restart store ~now:31. ~operation_id |> ok));
    let complete = Keeper_chat_operation_settlement.succeed_running store ~now:32. ~operation_id ~outcome_ref:"answer" |> ok in
    check bool "the request is answered" true (match complete.state with Operation.Succeeded _ -> true | _ -> false)))

let test_binding_and_edit_refusal () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  rejected (Keeper_chat_retry_wait.defer_direct_runtime_retry store ~now:12. ~operation_id
    ~execution_digest:(String.make 64 '0') ~continuation:(continuation ()));
  check bool "wrong digest did not clear input" true ((current store).input = Some input);
  ignore (defer store original (continuation ()) |> ok);
  rejected (Keeper_chat_operation_queue.edit_queued store ~operation_id ~input:(`Assoc ["message", `String "different work"]));
  check bool "checkpointed input cannot be edited" true ((current store).input = Some input)))

let test_commit_faults_keep_one_bound_continuation () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  let retry = continuation () in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected (defer store original retry);
  check bool "rollback keeps running operation" true (match (current store).state with Operation.Running _ -> true | _ -> false);
  check bool "rollback leaves no detached continuation" true ((Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id |> ok) = None);
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  ignore (defer store original retry |> ok);
  assert_bound store retry;
  ignore (defer store original retry |> ok);
  check int "one original queued operation" 1 (Keeper_chat_operation_store.inventory store |> ok).queued_count))

let test_resume_uncertain_commit_is_read_back () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  let retry = continuation () in
  ignore (defer store original retry |> ok);
  ignore (claim store);
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:13. ~operation_id ~observed:retry |> ok;
  check bool "resumed phase independently confirmed" true (match (execution store).phase with
      | Semantic.Resuming_runtime_retry observed -> Semantic.equal_runtime_retry retry observed
      | Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _ | Semantic.Resuming_gate _ | Semantic.Preparation_wait _ | Semantic.Suspended _
      | Semantic.Recovering _ | Semantic.Settled _ -> false);
  check bool "input retained while execution is active" true ((current store).input = Some input)))

let test_cancel_releases_both_inputs () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  ignore (defer store original (continuation ()) |> ok);
  let cancelled = Keeper_chat_operation_settlement.cancel_queued store ~now:13. ~operation_id |> ok in
  check bool "chat cancellation" true (match cancelled.state with Operation.Cancelled _ -> true | _ -> false);
  check bool "semantic cancellation" true ((execution store).phase = Semantic.Settled {terminal=Semantic.Cancelled; unbound_approvals=[]});
  check bool "both bodies released" true (cancelled.input = None && (execution store).input = None)))

let test_cooling_retry_is_not_claimable_until_not_before () = with_path (fun path ->
  (* A deferred retry whose next path rests carries [not_before]; claiming it
     earlier re-issues a refused call in a tight loop (2026-09-10 drain
     investigation, RFC-provider-path-rest §3.4). *)
  let retry_with_backoff not_before =
    Semantic.runtime_retry ~not_before:(Some not_before)
      ~checkpoint:(checkpoint "provider throttled the original call")
      ~assignment_id:"direct-assignment" ~failed_runtime_id:"rate-limited-runtime"
      ~next_runtime_id:"alternate-runtime" ~later_runtime_ids:["final-runtime"] |> string_ok in
  with_open path (fun store ->
    let original = admitted store in
    ignore (defer store original (retry_with_backoff 100.) |> ok);
    (* The idempotent re-defer path keeps the persisted continuation when the
       identity matches — not_before is scheduling metadata, not identity — so
       the first backoff wins and the fresh 200. is discarded. Pin that:
       claimable at 150. proves the persisted value is 100., not 200. *)
    ignore (defer store original (retry_with_backoff 200.) |> ok);
    let before_priority = Keeper_chat_operation_store.get store operation_id |> ok in
    (match Keeper_chat_operation_queue.move_queued_to_front store ~now:12. ~operation_id with
     | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
     | _ -> fail "run-next bypassed provider retry readiness");
    check bool "refused priority leaves queued continuation intact" true
      ((Keeper_chat_operation_store.get store operation_id |> ok) = before_priority);
    check bool "cooling retry is not claimable" false (Keeper_chat_operation_queue.has_claimable_queued store ~now:12. |> ok);
    check bool "claim skips the cooling retry" true ((Keeper_chat_operation_queue.claim_next store ~now:12. |> ok) = None);
    let independent = Operation.Operation_id.of_string "independent-work" |> string_ok in
    Keeper_chat_operation_queue.submit store ~now:13. ~operation_id:independent ~source ~input |> ok |> ignore;
    (match Keeper_chat_operation_queue.claim_next store ~now:14. |> ok with
     | Some operation -> check bool "new work claimed ahead of the cooling retry" true
         (Operation.Operation_id.equal independent operation.operation_id)
     | None -> fail "the cooling head blocked independent work");
    Keeper_chat_operation_settlement.succeed_running store ~now:15. ~operation_id:independent ~outcome_ref:"done" |> ok |> ignore;
    check bool "backoff still running" false (Keeper_chat_operation_queue.has_claimable_queued store ~now:99. |> ok);
    check bool "first backoff wins over an idempotent re-defer" true (Keeper_chat_operation_queue.has_claimable_queued store ~now:150. |> ok));
  with_open path (fun store ->
    check bool "backoff survives a restart" false (Keeper_chat_operation_queue.has_claimable_queued store ~now:99. |> ok);
    check bool "eligible at the exact retry deadline" true
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:100. |> ok);
    check bool "backoff elapsed makes the retry claimable" true (Keeper_chat_operation_queue.has_claimable_queued store ~now:201. |> ok);
    match Keeper_chat_operation_queue.claim_next store ~now:201. |> ok with
    | Some operation -> check bool "original operation claimed after backoff" true
        (Operation.Operation_id.equal operation_id operation.operation_id)
    | None -> fail "cooling retry never became claimable"))

let test_retry_dependency_update_is_exact_and_durable () = with_path (fun path ->
  let retry ~not_before ~assignment_id ~next_runtime_id =
    Semantic.runtime_retry ~not_before ~checkpoint:(checkpoint "owned completed effects")
      ~assignment_id ~failed_runtime_id:"rate-limited-runtime" ~next_runtime_id
      ~later_runtime_ids:[] |> string_ok in
  let original = retry ~not_before:(Some 100.) ~assignment_id:"old-lane" ~next_runtime_id:"old-path" in
  let rebased = retry ~not_before:(Some 300.) ~assignment_id:"new-lane" ~next_runtime_id:"new-path" in
  with_open path (fun store ->
    let operation = admitted store in
    ignore (defer store operation original |> ok);
    check bool "current dependency rebases atomically" true
      (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:20. ~operation_id
        ~observed:original ~replacement:rebased |> ok);
    check bool "old deadline does not bypass new path rest" false
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:150. |> ok);
    check bool "stale witness cannot clear replacement rest" false
      (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:21. ~operation_id
        ~observed:original ~replacement:(retry ~not_before:None ~assignment_id:"old-lane" ~next_runtime_id:"old-path") |> ok);
    rejected (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:22. ~operation_id
      ~observed:rebased ~replacement:(continuation ~bytes:"different effects" ()));
    check bool "input retained" true ((current store).input = Some input));
  with_open path (fun store ->
    check bool "restart preserves new rest without a live witness" false
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:150. |> ok);
    let released = retry ~not_before:None ~assignment_id:"new-lane" ~next_runtime_id:"new-path" in
    check bool "fresh evidence releases exact retry" true
      (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:151. ~operation_id
        ~observed:rebased ~replacement:released |> ok);
    check bool "released original becomes claimable" true
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:151. |> ok);
    let resumed = Keeper_chat_operation_queue.claim_next store ~now:151. |> ok |> Option.get in
    check bool "same operation retains execution identity" true
      (Operation.Operation_id.equal resumed.operation_id operation_id);
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:152. ~operation_id ~observed:released |> ok))

let test_batch_runtime_retry_keeps_frozen_members () = with_path (fun path ->
  let follower = Operation.Operation_id.of_string "batch-runtime-follower" |> string_ok in
  let arrival = Operation.Operation_id.of_string "batch-runtime-new-arrival" |> string_ok in
  with_open path (fun store ->
    List.iter (fun operation_id -> ignore (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id ~source ~input |> ok)) [operation_id; follower];
    let combined = `Assoc ["message", `String "frozen batch"] in
    let batch _ _ = Ok (Some {Keeper_chat_operation_queue.members=[operation_id; follower]; input=combined}) in
    let claimed = match Keeper_chat_operation_queue.claim_next ~batch store ~now:2. |> ok with Some value -> value | None -> fail "no batch" in
    let retry = continuation () in
    ignore (defer store claimed retry |> ok);
    ignore (Keeper_chat_operation_queue.submit store ~now:13. ~operation_id:arrival ~source ~input |> ok);
    let prioritized = Keeper_chat_operation_queue.move_queued_to_front store ~now:14. ~operation_id:follower |> ok in
    check bool "pending follower priority retains original request identity" true
      (Operation.Operation_id.equal prioritized.operation_id follower);
    check bool "pending follower resolves to frozen execution" true
      (Option.exists (fun (binding : Operation.batch_membership) -> Operation.Operation_id.equal binding.execution_id operation_id) prioritized.batch_membership);
    let forbidden _ _ = fail "resumed batch asked to reselect membership" in
    let resumed = match Keeper_chat_operation_queue.claim_next ~batch:forbidden store ~now:14. |> ok with Some value -> value | None -> fail "no retry" in
    check bool "same frozen aggregate" true (resumed.input = claimed.input);
    check int "same frozen members" 2 (List.length (Keeper_chat_operation_store.batch_operations store ~operation_id |> ok));
    check int "new arrival remains queued" 1 (Keeper_chat_operation_store.inventory store |> ok).queued_count;
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:15. ~operation_id ~observed:retry |> ok;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:16. ~operation_id ~outcome_ref:"shared-retry" |> ok);
    match Keeper_chat_operation_store.get store follower |> ok with
    | Some {Operation.state=Operation.Succeeded _; _} -> ()
    | _ -> fail "follower was not settled by resumed execution"))

(* The execution of the batch waits for another runtime, which puts it behind a
   later request, and its second run fails. *)
let test_failed_batch_is_listed_where_its_execution_stands () = with_path (fun path ->
  let follower = Operation.Operation_id.of_string "failed-batch-follower" |> string_ok in
  let later = Operation.Operation_id.of_string "failed-batch-later-request" |> string_ok in
  with_open path (fun store ->
    let submit now operation_id =
      ignore (Keeper_chat_operation_queue.submit store ~now ~operation_id ~source ~input |> ok) in
    let claim_at now = Keeper_chat_operation_queue.claim_next store ~now |> ok |> Option.get in
    List.iter (submit 1.) [operation_id; follower];
    let batch _ _ = Ok (Some {Keeper_chat_operation_queue.members=[operation_id; follower]; input}) in
    let claimed = Keeper_chat_operation_queue.claim_next ~batch store ~now:2. |> ok |> Option.get in
    submit 3. later;
    let retry = continuation () in
    ignore (defer store claimed retry |> ok);
    let first = claim_at 13. in
    ignore (Keeper_chat_operation_settlement.fail_running store ~now:14. ~operation_id:first.operation_id
      ~kind:Operation.Turn_exception ~detail:"turn failed" ~outcome_ref:None |> ok);
    ignore (claim_at 15.);
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:16. ~operation_id ~observed:retry |> ok;
    ignore (Keeper_chat_operation_settlement.fail_running store ~now:20. ~operation_id
      ~kind:Operation.Turn_exception ~detail:"turn failed" ~outcome_ref:None |> ok);
    check (list string) "the execution comes before the other member"
      ["failed-batch-later-request"; "direct-runtime-continuation"; "failed-batch-follower"]
      (List.map (fun (row : Operation.t) -> Operation.Operation_id.to_string row.operation_id)
         (Keeper_chat_operation_store.list_failed store |> ok))))

let test_runtime_retry_yields_to_waiting_input () = with_path (fun path ->
  with_open path (fun store ->
    let first = admitted store in
    let second = Operation.Operation_id.of_string "runtime-retry-second" |> string_ok in
    let third = Operation.Operation_id.of_string "runtime-retry-third" |> string_ok in
    let retry = continuation () in
    let submitted = Keeper_chat_operation_queue.submit store ~now:11. ~operation_id:second ~source ~input |> ok in
    let second_row = match submitted with Keeper_chat_operation_queue.Accepted row | Keeper_chat_operation_queue.Existing row -> row in
    let queued = defer store first retry |> ok in
    check int64 "one queue position per defer" (Int64.succ second_row.sequence) queued.sequence;
    ignore (Keeper_chat_operation_queue.submit store ~now:13. ~operation_id:third ~source ~input |> ok);
    ignore (Keeper_chat_retry_wait.defer_direct_runtime_retry store ~now:14. ~operation_id
      ~execution_digest:first.execution_digest ~continuation:retry |> ok);
    let claim_id now expected =
      let row = Keeper_chat_operation_queue.claim_next store ~now |> ok |> Option.get in
      check bool "durable runtime retry queue order" true
        (Operation.Operation_id.equal expected row.operation_id) in
    claim_id 15. second;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:16. ~operation_id:second ~outcome_ref:"second" |> ok);
    claim_id 17. operation_id;
    assert_bound store retry;
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:18. ~operation_id ~observed:retry |> ok;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:19. ~operation_id ~outcome_ref:"original retry result" |> ok);
    check bool "original continuation completed" true (Semantic.is_terminal (execution store));
    claim_id 20. third;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:21. ~operation_id:third ~outcome_ref:"third" |> ok)))

(* A reply fails while an earlier operation waits. The input of that operation
   was sent before the failure and its checkpoint sends no other, so its own
   reply, delivered or not, does not end what the next input has to say. *)
let test_a_resumed_reply_keeps_an_earlier_failure ~delivered () = with_path (fun path ->
  with_open path (fun store ->
    let failed = Operation.Operation_id.of_string "failed-meanwhile" |> string_ok in
    let next = Operation.Operation_id.of_string "next-input" |> string_ok in
    let undelivered what expected =
      let scope =
        { Keeper_chat_operation_store.current_input = ()
        ; read_source = (fun _ -> Ok ())
        ; hears_failure = (fun ~input:() ~failed:() -> true)
        }
      in
      let notices = Keeper_chat_operation_store.undelivered_replies store ~scope |> ok in
      check (list string) what
        (List.map Operation.Operation_id.to_string expected)
        (List.map (fun (reply : Operation.t) -> Operation.Operation_id.to_string reply.operation_id)
           notices.replies) in
    let claim_id now expected =
      let row = Keeper_chat_operation_queue.claim_next store ~now |> ok |> Option.get in
      check bool "queue order" true (Operation.Operation_id.equal expected row.operation_id) in
    let settle now operation_id ~delivered =
      ignore ((if delivered then Keeper_chat_operation_settlement.succeed_running store ~now ~operation_id ~outcome_ref:"turn"
        else Keeper_chat_operation_settlement.fail_running store ~now ~operation_id ~kind:Operation.Delivery_failed
          ~detail:"the channel refused it" ~outcome_ref:(Some "turn")) |> ok) in
    let original = admitted store in
    let retry = continuation () in
    ignore (Keeper_chat_operation_queue.submit store ~now:11. ~operation_id:failed ~source ~input |> ok);
    ignore (defer store original retry |> ok);
    claim_id 13. failed;
    settle 14. failed ~delivered:false;
    undelivered "the reply that failed" [failed];
    claim_id 15. operation_id;
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:16. ~operation_id ~observed:retry |> ok;
    settle 17. operation_id ~delivered;
    undelivered "the resumed turn was not told"
      (if delivered then [failed] else [failed; operation_id]);
    ignore (Keeper_chat_operation_queue.submit store ~now:18. ~operation_id:next ~source ~input |> ok);
    claim_id 19. next;
    settle 20. next ~delivered:true;
    undelivered "the next input was" []))

type release = Retry_clock | Input_clock | Revalidation | Prioritized | Already_due

let test_deadline_releases_once mode () =
  let second = Operation.Operation_id.of_string "during-wait" |> string_ok in
  let third = Operation.Operation_id.of_string "after-release" |> string_ok in
  let released = continuation () in
  let at = if mode = Already_due then 12. else 100. in
  let retry = Semantic.runtime_retry ~not_before:(Some at) ~checkpoint:released.checkpoint
      ~assignment_id:released.assignment_id ~failed_runtime_id:released.failed_runtime_id
      ~next_runtime_id:released.next_runtime_id ~later_runtime_ids:released.later_runtime_ids |> string_ok in
  let expect store now id =
    match Keeper_chat_operation_queue.claim_next store ~now |> ok with
    | Some operation ->
      check string "oldest eligible original" (Operation.Operation_id.to_string id)
        (Operation.Operation_id.to_string operation.operation_id)
    | None -> fail "queue unexpectedly empty"
  in
  with_path @@ fun path ->
  with_open path (fun store ->
    let original = admitted store in
    (match mode with
     | Input_clock ->
       let restart = Semantic.input_restart ~attempt:1 ~earliest_start:at |> string_ok in
       ignore (Keeper_chat_retry_wait.defer_direct_input_restart store ~now:12. ~operation_id
         ~execution_digest:original.execution_digest ~restart |> ok)
     | Retry_clock | Revalidation | Prioritized | Already_due ->
       ignore (defer store original retry |> ok));
    ignore (Keeper_chat_operation_queue.submit store ~now:20. ~operation_id:second ~source ~input |> ok));
  with_open path (fun store ->
    let before = (current store).sequence and recorded = execution store in
    check bool "read-only eligibility probe" true (Keeper_chat_operation_queue.has_claimable_queued store ~now:100. |> ok);
    check bool "read does not consume the deadline" true (execution store = recorded);
    (match mode with
     | Revalidation ->
       check bool "owner clears wait at deadline" true
         (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:100. ~operation_id
            ~observed:retry ~replacement:released |> ok)
     | Prioritized -> ignore (Keeper_chat_operation_queue.move_queued_to_front store ~now:100. ~operation_id |> ok)
     | Already_due -> ()
     | Retry_clock | Input_clock ->
       Keeper_chat_operation_store.For_testing.fail_next_commit Fail_before_commit;
       (match Keeper_chat_operation_queue.claim_next store ~now:100. with
        | Error (Keeper_chat_operation_store.Store_unavailable _) -> ()
        | _ -> fail "aborted claim reported as committed");
       Keeper_chat_operation_store.For_testing.clear_commit_fault ();
       check bool "failed claim keeps the wait" true (execution store = recorded);
       check int64 "failed claim keeps the position" before (current store).sequence);
    match mode with
    | Prioritized | Already_due -> expect store 100. operation_id
    | Input_clock | Revalidation | Retry_clock ->
      expect store 100. second;
      check bool "released behind work queued while waiting" true
        (Int64.compare (current store).sequence before > 0);
      ignore (Keeper_chat_operation_settlement.succeed_running store ~now:101. ~operation_id:second ~outcome_ref:"second" |> ok));
  match mode with
  | Prioritized | Already_due -> ()
  | Input_clock | Revalidation | Retry_clock ->
    with_open path (fun store ->
      let placed = current store in
      ignore (Keeper_chat_operation_queue.submit store ~now:102. ~operation_id:third ~source ~input |> ok);
      expect store 103. operation_id;
      check int64 "no second move after restart" placed.sequence (current store).sequence;
      (match mode with
       | Input_clock ->
         check bool "input restart still bound" true
           (Option.is_some (Keeper_chat_retry_wait.begin_direct_input_restart store ~now:104. ~operation_id |> ok))
       | _ -> Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:104. ~operation_id ~observed:retry |> ok);
      ignore (Keeper_chat_operation_settlement.succeed_running store ~now:105. ~operation_id ~outcome_ref:"resumed" |> ok);
      expect store 106. third)
;;

let test_same_deadline_keeps_queue_order () = with_path @@ fun path ->
  let id name = Operation.Operation_id.of_string name |> string_ok in
  let older = id "z-first" and newer = id "a-second" in
  let submit store now operation_id =
    Keeper_chat_operation_queue.submit store ~now ~operation_id ~source ~input |> ok |> ignore in
  let take store now wanted =
    match Keeper_chat_operation_queue.claim_next store ~now |> ok with
    | None -> fail "no eligible work"
    | Some row ->
      check bool "FIFO by position, not scope" true
        (Operation.Operation_id.equal wanted row.operation_id);
      row in
  with_open path (fun store ->
    let wait now id =
      submit store now id;
      let row = take store (now +. 1.) id in
      let restart = Semantic.input_restart ~attempt:1 ~earliest_start:100. |> string_ok in
      Keeper_chat_retry_wait.defer_direct_input_restart store ~now:(now +. 2.) ~operation_id:id
        ~execution_digest:row.execution_digest ~restart |> ok |> ignore in
    wait 10. older;
    wait 20. newer;
    submit store 30. operation_id);
  with_open path (fun store ->
    ignore (take store 100. operation_id);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:101. ~operation_id ~outcome_ref:"waiting" |> ok);
    ignore (take store 102. older);
    ignore (Keeper_chat_retry_wait.begin_direct_input_restart store ~now:103. ~operation_id:older |> ok);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:104. ~operation_id:older ~outcome_ref:"first" |> ok);
    ignore (take store 105. newer))
;;

let test_operator_order_and_live_extension extend () = with_path (fun path ->
  let waiting = continuation () in
  let retry at = Semantic.runtime_retry ~not_before:(Some at) ~checkpoint:waiting.checkpoint
    ~assignment_id:waiting.assignment_id ~failed_runtime_id:waiting.failed_runtime_id
    ~next_runtime_id:waiting.next_runtime_id ~later_runtime_ids:waiting.later_runtime_ids |> string_ok in
  let peer = Operation.Operation_id.of_string "manual-peer" |> string_ok in
  with_open path (fun store ->
    let first = admitted store in
    ignore (defer store first (retry 100.) |> ok);
    ignore (Keeper_chat_operation_queue.submit store ~now:20. ~operation_id:peer ~source ~input |> ok);
    if extend then (
      ignore (Keeper_chat_operation_queue.move_queued_to_front store ~now:100. ~operation_id:peer |> ok);
      check bool "moving a peer preserves the exact live witness" true
        (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:101. ~operation_id
           ~observed:(retry 100.) ~replacement:(retry 200.) |> ok);
      ignore (Keeper_chat_operation_queue.claim_next store ~now:102. |> ok);
      ignore (Keeper_chat_operation_settlement.succeed_running store ~now:103. ~operation_id:peer ~outcome_ref:"peer" |> ok);
      check bool "extension still blocks" true (Keeper_chat_operation_queue.claim_next store ~now:199. |> ok = None))
    else (
      ignore (Keeper_chat_operation_queue.move_queued_to_end store ~now:100. ~operation_id:peer |> ok);
      let first = Keeper_chat_operation_queue.claim_next store ~now:101. |> ok |> Option.get in
      check bool "manual last stays last" true (Operation.Operation_id.equal operation_id first.operation_id))))
;;

let test_mixed_waits_commit_in_sequence () = with_path (fun path ->
  let id s = Operation.Operation_id.of_string s |> string_ok in
  let oldest = id "zz-input" and middle = id "z-middle" and newest = id "a-newest" in
  let submit store now operation_id =
    Keeper_chat_operation_queue.submit store ~now ~operation_id ~source ~input |> ok |> ignore in
  let take store now id =
    let row = Keeper_chat_operation_queue.claim_next store ~now |> ok |> Option.get in
    check bool "expected execution" true (Operation.Operation_id.equal row.operation_id id);
    row in
  let updates = with_open path (fun store ->
    submit store 1. oldest;
    let claimed = take store 2. oldest in
    let restart = Semantic.input_restart ~attempt:1 ~earliest_start:100. |> string_ok in
    Keeper_chat_retry_wait.defer_direct_input_restart store ~now:3. ~operation_id:oldest
      ~execution_digest:claimed.execution_digest ~restart |> ok |> ignore;
    let defer now operation_id =
      submit store now operation_id;
      let claimed = take store (now +. 1.) operation_id in
      let ready = continuation ~bytes:(Operation.Operation_id.to_string operation_id) () in
      let waiting = Semantic.runtime_retry ~not_before:(Some 100.) ~checkpoint:ready.checkpoint
        ~assignment_id:ready.assignment_id ~failed_runtime_id:ready.failed_runtime_id
        ~next_runtime_id:ready.next_runtime_id ~later_runtime_ids:ready.later_runtime_ids |> string_ok in
      ignore (Keeper_chat_retry_wait.defer_direct_runtime_retry store ~now:(now +. 2.) ~operation_id
        ~execution_digest:claimed.execution_digest ~continuation:waiting |> ok);
      operation_id, waiting, ready in
    let b = defer 10. middle in
    let c = defer 20. newest in
    submit store 30. operation_id;
    [c;b]) in
  let sequence store id = (Keeper_chat_operation_store.get store id |> ok |> Option.get).sequence in
  with_open path (fun store ->
    let positions () = List.map (sequence store) [oldest; middle; newest] in
    let before = positions () in
    Keeper_chat_operation_store.For_testing.fail_next_commit Fail_before_commit;
    rejected (Keeper_chat_retry_wait.update_direct_runtime_retry_waits store ~now:100. updates);
    Keeper_chat_operation_store.For_testing.clear_commit_fault ();
    check (list int64) "rollback keeps every position" before (positions ());
    check int "all exact witnesses survive rollback" 2
      (List.length (Keeper_chat_retry_wait.update_direct_runtime_retry_waits store ~now:100. updates |> ok));
    let release = positions () in
    check int "repeat observation is stale" 0
      (List.length (Keeper_chat_retry_wait.update_direct_runtime_retry_waits store ~now:101. updates |> ok));
    check (list int64) "stale batch cannot move originals again" release (positions ()));
  with_open path (fun store ->
    let order = List.map (sequence store) [operation_id; oldest; middle; newest] in
    check (list int64) "release follows queue order, not callback or scope order"
      (List.sort_uniq Int64.compare order) order;
    ignore (take store 102. operation_id)))
;;

let test_runtime_dependency_release_takes_a_new_place () = with_path (fun path ->
  with_open path (fun store ->
    let first = admitted store in
    let released = continuation () in
    let waiting = Semantic.runtime_retry ~not_before:(Some 100.) ~checkpoint:released.checkpoint
      ~assignment_id:released.assignment_id ~failed_runtime_id:released.failed_runtime_id
      ~next_runtime_id:released.next_runtime_id ~later_runtime_ids:released.later_runtime_ids |> string_ok in
    ignore (defer store first waiting |> ok);
    check bool "dependency wait blocks original" true (Keeper_chat_operation_queue.claim_next store ~now:13. |> ok = None);
    let second = Operation.Operation_id.of_string "dependency-second" |> string_ok in
    let third = Operation.Operation_id.of_string "dependency-third" |> string_ok in
    ignore (Keeper_chat_operation_queue.submit store ~now:14. ~operation_id:second ~source ~input |> ok);
    check bool "exact dependency release commits" true
      (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:15. ~operation_id ~observed:waiting ~replacement:released |> ok);
    ignore (Keeper_chat_operation_queue.submit store ~now:16. ~operation_id:third ~source ~input |> ok);
    check bool "stale witness does not release twice" false
      (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:17. ~operation_id ~observed:waiting ~replacement:released |> ok);
    ignore (Keeper_chat_retry_wait.update_direct_runtime_retry_wait store ~now:18. ~operation_id ~observed:released ~replacement:released |> ok);
    let run now expected =
      let row = Keeper_chat_operation_queue.claim_next store ~now |> ok |> Option.get in
      check bool "dependency release preserves queue order" true
        (Operation.Operation_id.equal expected row.operation_id) in
    run 19. second;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:20. ~operation_id:second ~outcome_ref:"second" |> ok);
    run 21. operation_id;
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:22. ~operation_id ~observed:released |> ok;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:23. ~operation_id ~outcome_ref:"released retry" |> ok);
    run 24. third;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:25. ~operation_id:third ~outcome_ref:"third" |> ok)))

let test_cooperative_checkpoint_preserves_identity_and_yields_to_steering () = with_path (fun path ->
  let saved = Semantic.Agent_core (checkpoint "cooperative tool results") in
  with_open path (fun store ->
    let first = admitted store in
    let steering = Operation.Operation_id.of_string "new-user-steering" |> string_ok in
    let steering_row = match Keeper_chat_operation_queue.submit store ~now:11. ~operation_id:steering ~source
        ~input:(`Assoc ["message", `String "change direction"]) |> ok with
      | Keeper_chat_operation_queue.Accepted row | Keeper_chat_operation_queue.Existing row -> row in
    let queued = Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:12. ~operation_id
      ~execution_digest:first.execution_digest ~checkpoint:saved |> ok in
    check int64 "one queue position per checkpoint defer" (Int64.succ steering_row.sequence) queued.sequence;
    check bool "checkpoint keeps original input" true (queued.input = first.input);
    check bool "checkpoint is unfinished" true (queued.state = Operation.Queued);
    check bool "no provider retry invented" true (Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id |> ok = None);
    let next = Keeper_chat_operation_queue.claim_next store ~now:13. |> ok |> Option.get in
    check bool "new user steering precedes continuation" true (Operation.Operation_id.equal steering next.operation_id);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:14. ~operation_id:steering ~outcome_ref:"steering" |> ok);
    ignore (Keeper_chat_operation_queue.claim_next store ~now:15. |> ok));
  with_open path (fun store ->
    check int "claim crash retains unconsumed checkpoint" 0 (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:16. |> ok));
    ignore (Keeper_chat_operation_queue.claim_next store ~now:17. |> ok);
    rejected (Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:18. ~operation_id ~observed:(Semantic.Agent_core (checkpoint "wrong")));
    Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:18. ~operation_id ~observed:saved |> ok;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:19. ~operation_id ~outcome_ref:"actual-answer" |> ok);
    check bool "actual answer settles semantic execution" true (Semantic.is_terminal (execution store));
    check bool "success releases original input" true ((current store).input = None)))

let test_fresh_batch_stops_before_queued_continuation () = with_path (fun path ->
  with_open path (fun store ->
    let continuation = admitted store in
    let saved = Semantic.Agent_core (checkpoint "batch ordering boundary") in
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:12. ~operation_id
      ~execution_digest:continuation.execution_digest ~checkpoint:saved |> ok);
    let first = Operation.Operation_id.of_string "fresh-before-continuation" |> string_ok in
    let later = Operation.Operation_id.of_string "fresh-after-continuation" |> string_ok in
    (* Interactive admission explicitly moves the new chat ahead of B. The
       subsequent ordinary admission stays behind B in durable FIFO order. *)
    ignore (Keeper_chat_operation_queue.submit ~priority:(fun _ _ -> Ok None) store ~now:13.
      ~operation_id:first ~source ~input |> ok);
    ignore (Keeper_chat_operation_queue.submit store ~now:14. ~operation_id:later ~source ~input |> ok);
    let queued = Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10 |> ok in
    check (list string) "durable queue has a continuation between fresh chats"
      ["fresh-before-continuation"; "direct-runtime-continuation";
       "fresh-after-continuation"]
      (List.map (fun (row : Operation.t) -> Operation.Operation_id.to_string row.operation_id) queued);
    let select (_head : Operation.t) candidates =
      match candidates with
      | [_; _] ->
        Ok (Some {Keeper_chat_operation_queue.members=List.map (fun (row : Operation.t) -> row.operation_id) candidates;
          input})
      | [_] -> Ok None
      | [] | _ :: _ :: _ -> fail "unexpected fresh candidate range"
    in
    let claim now = match Keeper_chat_operation_queue.claim_next ~batch:select store ~now |> ok with
      | Some row -> row | None -> fail "queued operation was not claimable" in
    let first_run = claim 15. in
    check bool "first fresh chat claims first" true
      (Operation.Operation_id.equal first first_run.operation_id);
    check int "continuation keeps later fresh chat out of batch" 1
      (List.length (Keeper_chat_operation_store.batch_operations store ~operation_id:first |> ok));
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:16. ~operation_id:first
      ~outcome_ref:"first-answer" |> ok);
    let continuation_run = claim 17. in
    check bool "continuation retains its queue position" true
      (Operation.Operation_id.equal operation_id continuation_run.operation_id);
    Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:18. ~operation_id ~observed:saved |> ok;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:19. ~operation_id
      ~outcome_ref:"continuation-answer" |> ok);
    let later_run = claim 20. in
    check bool "later fresh chat runs after continuation" true
      (Operation.Operation_id.equal later later_run.operation_id)))
;;

let test_fresh_batch_stops_before_frozen_leader () = with_path (fun path ->
  with_open path (fun store ->
    let follower = Operation.Operation_id.of_string "frozen-barrier-follower" |> string_ok in
    List.iter (fun member ->
      ignore (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:member ~source ~input |> ok))
      [operation_id; follower];
    let frozen _ _ = Ok (Some {Keeper_chat_operation_queue.members=[operation_id; follower];
      input=`Assoc ["message", `String "frozen original batch"]}) in
    let leader = match Keeper_chat_operation_queue.claim_next ~batch:frozen store ~now:2. |> ok with
      | Some row -> row | None -> fail "original batch was not claimed" in
    let saved = Semantic.Agent_core (checkpoint "frozen leader boundary") in
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:3. ~operation_id
      ~execution_digest:leader.execution_digest ~checkpoint:saved |> ok);
    let first = Operation.Operation_id.of_string "fresh-before-frozen" |> string_ok in
    let later = Operation.Operation_id.of_string "fresh-after-frozen" |> string_ok in
    ignore (Keeper_chat_operation_queue.submit ~priority:(fun _ _ -> Ok None) store ~now:4.
      ~operation_id:first ~source ~input |> ok);
    ignore (Keeper_chat_operation_queue.submit store ~now:5. ~operation_id:later ~source ~input |> ok);
    let queued = Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10 |> ok in
    check (list string) "frozen leader remains between fresh messages"
      ["fresh-before-frozen"; "direct-runtime-continuation";
       "fresh-after-frozen"]
      (List.map (fun (row : Operation.t) -> Operation.Operation_id.to_string row.operation_id) queued);
    let select (_head : Operation.t) candidates =
      match candidates with
      | [_; _] -> Ok (Some {Keeper_chat_operation_queue.members=List.map
          (fun (row : Operation.t) -> row.operation_id) candidates; input})
      | [_] -> Ok None
      | [] | _ :: _ :: _ -> fail "unexpected candidate range around frozen leader"
    in
    let claim now = match Keeper_chat_operation_queue.claim_next ~batch:select store ~now |> ok with
      | Some row -> row | None -> fail "queued operation was not claimable" in
    let first_run = claim 6. in
    check bool "fresh chat before frozen leader runs alone" true
      (Operation.Operation_id.equal first first_run.operation_id);
    check int "frozen leader blocks a later fresh batch member" 1
      (List.length (Keeper_chat_operation_store.batch_operations store ~operation_id:first |> ok));
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:7. ~operation_id:first
      ~outcome_ref:"first-answer" |> ok);
    let resumed = claim 8. in
    check bool "frozen leader retains the next slot" true
      (Operation.Operation_id.equal operation_id resumed.operation_id);
    check int "frozen follower remains bound to its leader" 2
      (List.length (Keeper_chat_operation_store.batch_operations store ~operation_id |> ok));
    Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:9. ~operation_id ~observed:saved |> ok;
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:10. ~operation_id
      ~outcome_ref:"frozen-answer" |> ok);
    check bool "later fresh message runs after frozen leader" true
      (Operation.Operation_id.equal later (claim 11.).operation_id)))
;;

let test_cooperative_checkpoint_commit_fault_and_cancel () = with_path (fun path ->
  with_open path (fun store ->
    let first = admitted store in
    let saved = Semantic.Agent_core (checkpoint "saved") in
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
    rejected (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:12. ~operation_id
      ~execution_digest:first.execution_digest ~checkpoint:saved);
    check bool "failed defer leaves operation running" true
      (match (current store).state with Operation.Running _ -> true | _ -> false);
    check bool "failed defer has no checkpoint authority" true (Keeper_chat_checkpoint_wait.direct_checkpoint store ~operation_id |> ok = None);
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:13. ~operation_id
      ~execution_digest:first.execution_digest ~checkpoint:saved |> ok);
    ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:14. ~operation_id |> ok);
    check bool "cancel settles checkpoint authority" true (Semantic.is_terminal (execution store));
    check bool "cancel does not authorize resume" true (Keeper_chat_checkpoint_wait.direct_checkpoint store ~operation_id |> ok = None)))

let test_official_checkpoint_retains_session_input_and_cancel_boundary () = with_path (fun path ->
  let steering = Operation.Operation_id.of_string "official-new-user-steering" |> string_ok in
  let first, saved = with_open path (fun store ->
    let first = admitted store in
    let seed = match Semantic.create ~id:(Scope.direct_operation operation_id) ~input ~sources:[] ~now:10. with
      | Ok value -> value | Error error -> fail (Semantic.error_to_string error) in
    let checkpoint : Semantic.official_client_checkpoint =
      { client_kind = Codex; runtime_id = "codex.test"; session_id = "original-thread";
        turn_id = "yielded-turn"; tool_surface_sha256 = Agent_core_sha256.digest_string "original tools";
        frame = seed.frame } in
    let authority = Semantic.Official_client checkpoint in
    ignore (Keeper_chat_operation_queue.submit store ~now:11. ~operation_id:steering ~source
      ~input:(`Assoc ["message", `String "New steering for the original task"]) |> ok);
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
    rejected (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:12. ~operation_id
      ~execution_digest:first.execution_digest ~checkpoint:authority);
    check bool "failed official retention does not report success" true
      (match (current store).state with Operation.Running _ -> true | _ -> false);
    check bool "failed official retention has no resume authority" true
      (Keeper_chat_checkpoint_wait.direct_checkpoint store ~operation_id |> ok = None);
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:12. ~operation_id
      ~execution_digest:first.execution_digest ~checkpoint:authority |> ok);
    check bool "original multimodal input remains durable" true ((current store).input = first.input);
    check bool "official yield is pending, not a fake provider retry" true
      ((current store).state = Operation.Queued && Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id |> ok = None);
    first, checkpoint) in
  let authority = Semantic.Official_client saved in
  let check_original store =
    let observed = current store in
    check bool "same admitted operation survives" true
      (Operation.Operation_id.equal first.operation_id observed.operation_id);
    check string "same admission digest survives" first.admission_digest observed.admission_digest;
    check string "same execution digest survives" first.execution_digest observed.execution_digest;
    check bool "original source and task payload survive" true
      (observed.source = first.source && observed.input = first.input);
    check bool "reopen preserves the official authority" true
      (match Keeper_chat_checkpoint_wait.direct_checkpoint store ~operation_id |> ok with
       | Some observed -> Semantic.equal_gate_checkpoint authority observed | None -> false)
  in
  with_open path (fun store ->
    check_original store;
    let next = Keeper_chat_operation_queue.claim_next store ~now:13. |> ok |> Option.get in
    check bool "new user steering runs before the yielded operation" true
      (Operation.Operation_id.equal steering next.operation_id);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:14. ~operation_id:steering ~outcome_ref:"steering-settled-turn" |> ok);
    let resumed = Keeper_chat_operation_queue.claim_next store ~now:15. |> ok |> Option.get in
    check bool "original operation claims after steering" true
      (Operation.Operation_id.equal operation_id resumed.operation_id);
    check_original store);
  with_open path (fun store ->
    check int "claim crash retains official continuation instead of failing it" 0
      (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:16. |> ok));
    check bool "claim crash restores unfinished operation" true ((current store).state = Operation.Queued);
    check_original store;
    ignore (Keeper_chat_operation_queue.claim_next store ~now:17. |> ok);
    rejected (Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:18. ~operation_id
      ~observed:(Semantic.Official_client {saved with session_id="unrelated-thread"}));
    check_original store;
    Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:18. ~operation_id ~observed:authority |> ok;
    Keeper_chat_preparation_wait.enter_direct_preparation store ~now:18. ~operation_id
      ~execution_digest:(current store).execution_digest |> ok;
    let advanced = Semantic.Official_client {saved with turn_id="next-yield"} in
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:19. ~operation_id
      ~execution_digest:(current store).execution_digest ~checkpoint:advanced |> ok);
    ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:20. ~operation_id |> ok);
    check bool "cancel terminalizes official continuation" true (Semantic.is_terminal (execution store));
    check bool "cancel removes resume authority" true (Keeper_chat_checkpoint_wait.direct_checkpoint store ~operation_id |> ok = None)))

let () = run "Keeper direct runtime continuation" ["durable owner journal", [
  test_case "move to end takes effect after release" `Quick (test_operator_order_and_live_extension false);
  test_case "priority cannot invalidate the live recheck" `Quick (test_operator_order_and_live_extension true);
  test_case "revalidation and timer releases share a transaction" `Quick test_mixed_waits_commit_in_sequence;
  test_case "simultaneous timers retain queue order" `Quick test_same_deadline_keeps_queue_order;
  test_case "retry deadline releases once across reopen" `Quick (test_deadline_releases_once Retry_clock);
  test_case "input deadline releases once across reopen" `Quick (test_deadline_releases_once Input_clock);
  test_case "owner revalidates a due retry before claim" `Quick (test_deadline_releases_once Revalidation);
  test_case "manual priority survives expiry" `Quick (test_deadline_releases_once Prioritized);
  test_case "an already due requeue moves only once" `Quick (test_deadline_releases_once Already_due);
  test_case "runtime retry yields once to waiting input" `Quick test_runtime_retry_yields_to_waiting_input;
  test_case "a resumed reply keeps an earlier failure" `Quick
    (test_a_resumed_reply_keeps_an_earlier_failure ~delivered:true);
  test_case "a resumed reply that fails keeps it too" `Quick
    (test_a_resumed_reply_keeps_an_earlier_failure ~delivered:false);
  test_case "runtime dependency release takes a new place once" `Quick test_runtime_dependency_release_takes_a_new_place;
  test_case "official checkpoint preserves original conversation without native replay" `Quick test_official_checkpoint_retains_session_input_and_cancel_boundary;
  test_case "cooperative checkpoint yields to steering and survives claim crash" `Quick test_cooperative_checkpoint_preserves_identity_and_yields_to_steering;
  test_case "fresh batch stops before a queued continuation" `Quick test_fresh_batch_stops_before_queued_continuation;
  test_case "fresh batch stops before a frozen batch leader" `Quick test_fresh_batch_stops_before_frozen_leader;
  test_case "cooperative checkpoint commit fault and cancel" `Quick test_cooperative_checkpoint_commit_fault_and_cancel;
  test_case "batch retry freezes members and excludes new arrivals" `Quick test_batch_runtime_retry_keeps_frozen_members;
  test_case "a failed batch is listed where its execution stands" `Quick test_failed_batch_is_listed_where_its_execution_stands;
  test_case "same operation survives and completes" `Quick test_same_operation_survives_and_completes;
  test_case "restart after claim requires exact checkpoint" `Quick test_restart_after_claim_requires_exact_checkpoint;
  test_case "a cut retry starts from its input" `Quick test_a_cut_retry_starts_from_its_input;
  test_case "input digest and queued edit binding" `Quick test_binding_and_edit_refusal;
  test_case "commit faults preserve one continuation" `Quick test_commit_faults_keep_one_bound_continuation;
  test_case "resume uncertain commit readback" `Quick test_resume_uncertain_commit_is_read_back;
  test_case "cancellation settles both records" `Quick test_cancel_releases_both_inputs;
  test_case "retry dependency update preserves durable ownership" `Quick test_retry_dependency_update_is_exact_and_durable;
  test_case "cooling retry waits for not_before" `Quick test_cooling_retry_is_not_claimable_until_not_before;
]]
