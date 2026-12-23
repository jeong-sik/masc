open Alcotest
module Keeper_chat_execution_record = Keeper_chat_execution_record
module Keeper_chat_operation_queue = Keeper_chat_operation_queue
module Keeper_chat_retry_wait = Keeper_chat_retry_wait
module Keeper_chat_operation_settlement = Keeper_chat_operation_settlement
module Keeper_chat_operation_store = Keeper_chat_operation_store
module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution
module Scope = Keeper_execution_scope_id

let ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
let string_ok = function Ok value -> value | Error error -> fail error
let semantic_ok = function Ok value -> value | Error error -> fail (Keeper_chat_execution_record.semantic_error_to_string error)
let rejected = function Error _ -> () | Ok _ -> fail "invalid restart was accepted"
let operation_id = Operation.Operation_id.of_string "direct-input-restart" |> string_ok
let source = `Assoc ["channel", `String "dashboard"; "thread_id", `String "keeper:writer"]
let input = `Assoc ["message", `String "Summarize the attached report"]
let input = match Operation.canonical_json input with
  | Ok input -> input | Error _ -> fail "invalid canonical input fixture"
let rec remove path =
  match Unix.lstat path with
  | {Unix.st_kind = Unix.S_DIR; _} ->
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Sys.remove path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
let with_path f =
  let root = Filename.temp_dir "direct-input-restart-" "" in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.For_testing.clear_commit_fault (); remove root)
    (fun () -> f (Filename.concat root Keeper_chat_operation_store.database_file))
let with_open path f =
  let store = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> ok) (fun () -> f store)
let current store = match Keeper_chat_operation_store.get store operation_id |> ok with
  | Some value -> value | None -> fail "operation disappeared"
let claim store ~now = match Keeper_chat_operation_queue.claim_next store ~now |> ok with
  | Some operation -> operation | None -> fail "operation was not claimable"
let admitted store =
  ignore (Keeper_chat_operation_queue.submit store ~now:10. ~operation_id ~source ~input |> ok);
  claim store ~now:11.
let restart ~attempt ~earliest_start =
  Semantic.input_restart ~attempt ~earliest_start |> string_ok
let defer ?(now = 12.) store (operation : Operation.t) restart =
  Keeper_chat_retry_wait.defer_direct_input_restart store ~now ~operation_id
    ~execution_digest:operation.execution_digest ~restart
let begin_restart store ~now = Keeper_chat_retry_wait.begin_direct_input_restart store ~now ~operation_id |> ok
let execution store =
  match Keeper_chat_execution_record.semantic_get store (Scope.direct_operation operation_id) |> semantic_ok with
  | Some value -> value | None -> fail "semantic execution disappeared"
let bound_restart store = Keeper_chat_retry_wait.direct_input_restart store ~operation_id |> ok
let waits_as_restart store ~attempt =
  match (execution store).phase with
  | Semantic.Recovering {origin = Semantic.Input_restart waiting; _} ->
    waiting.Semantic.attempt = attempt
  | _ -> false

let test_a_stalled_turn_waits_then_runs_again_from_its_input () = with_path (fun path ->
  with_open path (fun store ->
    let original = admitted store in
    check bool "a claim that carries no restart reports none" true
      (begin_restart store ~now:11.5 = None);
    check bool "no restart is bound before the stall" true (bound_restart store = None);
    let queued = defer store original (restart ~attempt:1 ~earliest_start:100.) |> ok in
    check bool "same operation back in the queue" true (queued.state = Operation.Queued);
    check bool "admitted input retained" true (queued.input = original.input);
    check string "same execution digest" original.execution_digest queued.execution_digest;
    check bool "the restart names its attempt" true (waits_as_restart store ~attempt:1);
    check bool "the settlement of a deferred child finds the bound restart" true
      (match bound_restart store with Some bound -> bound.Semantic.attempt = 1 | None -> false);
    check bool "not claimable before the earliest start" false
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:99. |> ok);
    check bool "the owner is told when to look again" true
      ((Keeper_chat_operation_queue.next_runtime_retry_wake store ~now:50. |> ok) = Some 100.));
  with_open path (fun store ->
    check bool "the wait survives a restart of the process" false
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:99. |> ok);
    check bool "eligible at the exact restart deadline" true
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:100. |> ok);
    check bool "claimable once the wait has passed" true
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:101. |> ok);
    let claimed = claim store ~now:101. in
    check bool "the run starts from the admitted input" true (claimed.input = Some input);
    (match begin_restart store ~now:102. with
     | Some taken -> check int "the claim reports the attempt it takes up" 1 taken.Semantic.attempt
     | None -> fail "a claimed restart reported none");
    check bool "the execution runs again" true ((execution store).phase = Semantic.Running);
    check bool "a running restart is no longer bound" true (bound_restart store = None);
    check bool "a second begin finds no restart" true (begin_restart store ~now:103. = None);
    ignore (defer ~now:104. store claimed (restart ~attempt:2 ~earliest_start:200.) |> ok);
    check bool "a second stall counts attempt 2" true (waits_as_restart store ~attempt:2));
  with_open path (fun store ->
    check bool "attempt 2 is not claimable early" false
      (Keeper_chat_operation_queue.has_claimable_queued store ~now:150. |> ok);
    ignore (claim store ~now:201.);
    (match begin_restart store ~now:202. with
     | Some taken -> check int "the count carries over" 2 taken.Semantic.attempt
     | None -> fail "the second restart reported none");
    let complete = Keeper_chat_operation_settlement.succeed_running store ~now:203. ~operation_id ~outcome_ref:"summary" |> ok in
    check bool "the operation completes" true
      (match complete.state with Operation.Succeeded _ -> true | _ -> false);
    check bool "the execution settles with it" true
      ((execution store).phase = Semantic.Settled Semantic.Completed)))

let test_a_claimed_restart_survives_a_crash_before_it_begins () = with_path (fun path ->
  with_open path (fun store ->
    let original = admitted store in
    ignore (defer store original (restart ~attempt:1 ~earliest_start:100.) |> ok);
    ignore (claim store ~now:101.));
  with_open path (fun store ->
    check int "a restart that has not begun is not interrupted" 0
      (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:110. |> ok));
    check bool "the operation is queued again" true ((current store).state = Operation.Queued);
    check bool "the restart stays bound with its count" true (waits_as_restart store ~attempt:1);
    ignore (claim store ~now:111.);
    match begin_restart store ~now:112. with
    | Some taken -> check int "the count survives the crash" 1 taken.Semantic.attempt
    | None -> fail "the requeued restart reported none"))

let test_a_begun_restart_is_not_replayed_after_a_crash () = with_path (fun path ->
  with_open path (fun store ->
    let original = admitted store in
    ignore (defer store original (restart ~attempt:1 ~earliest_start:100.) |> ok);
    ignore (claim store ~now:101.);
    ignore (begin_restart store ~now:102.));
  with_open path (fun store ->
    check int "a run that began is interrupted, as any running turn is" 1
      (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:110. |> ok));
    check bool "its effects are not replayed blindly" true
      (Keeper_chat_operation_queue.claim_next store ~now:111. |> ok = None);
    check bool "no restart stays bound" true (bound_restart store = None)))

let test_the_same_restart_commits_once () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  let waiting = restart ~attempt:1 ~earliest_start:100. in
  ignore (defer store original waiting |> ok);
  ignore (defer store original waiting |> ok);
  check int "one queued operation" 1 (Keeper_chat_operation_store.inventory store |> ok).queued_count;
  check bool "the restart is unchanged" true (waits_as_restart store ~attempt:1)))

let test_a_restart_needs_the_admitted_digest () = with_path (fun path -> with_open path (fun store ->
  ignore (admitted store);
  rejected (Keeper_chat_retry_wait.defer_direct_input_restart store ~now:12. ~operation_id
    ~execution_digest:(String.make 64 '0') ~restart:(restart ~attempt:1 ~earliest_start:100.));
  check bool "the operation keeps running" true
    (match (current store).state with Operation.Running _ -> true | _ -> false)))

let test_cancel_settles_a_queued_restart () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  ignore (defer store original (restart ~attempt:1 ~earliest_start:100.) |> ok);
  ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:20. ~operation_id |> ok);
  check bool "cancel settles the execution" true (Semantic.is_terminal (execution store))))

let test_the_restart_state_round_trips () = with_path (fun path -> with_open path (fun store ->
  let original = admitted store in
  ignore (defer store original (restart ~attempt:3 ~earliest_start:100.) |> ok);
  let stored = execution store in
  match Semantic.of_json (Semantic.to_json stored) with
  | Ok decoded ->
    check bool "decoded record is the stored one" true
      (Semantic.to_json decoded = Semantic.to_json stored)
  | Error error -> fail (Semantic.error_to_string error)))

let test_an_invalid_restart_is_refused () =
  rejected (Semantic.input_restart ~attempt:0 ~earliest_start:1.);
  rejected (Semantic.input_restart ~attempt:1 ~earliest_start:Float.nan);
  rejected (Semantic.input_restart ~attempt:1 ~earliest_start:(-1.))

let () = run "Keeper direct input restart" ["durable owner journal", [
  test_case "a stalled turn waits, then runs again from its input" `Quick
    test_a_stalled_turn_waits_then_runs_again_from_its_input;
  test_case "a claimed restart survives a crash before it begins" `Quick
    test_a_claimed_restart_survives_a_crash_before_it_begins;
  test_case "a begun restart is not replayed after a crash" `Quick
    test_a_begun_restart_is_not_replayed_after_a_crash;
  test_case "the same restart commits once" `Quick test_the_same_restart_commits_once;
  test_case "a restart needs the admitted digest" `Quick test_a_restart_needs_the_admitted_digest;
  test_case "cancel settles a queued restart" `Quick test_cancel_settles_a_queued_restart;
  test_case "the restart state round trips" `Quick test_the_restart_state_round_trips;
  test_case "an invalid restart is refused" `Quick test_an_invalid_restart_is_refused;
]]
