(** The receipt-wait transition table, driven against the real store.

    [Keeper_receipt_wait_state.step] writes every task and event pair. Each
    test case below builds a task in the pair's state in a fresh store, applies
    the event through the store function the table names, and compares what
    the store did with the table. A refused event must also leave the task
    where it was. *)

open Alcotest
module Execution = Keeper_semantic_execution
module Wait = Keeper_receipt_wait_state
module Chat = Keeper_chat_operation
module Scope = Keeper_execution_scope_id

let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
let semantic_ok = function Ok value -> value | Error error -> fail (Keeper_chat_execution_record.semantic_error_to_string error)
let string_ok = function Ok value -> value | Error detail -> fail detail

let with_store f =
  let directory = Filename.temp_dir "keeper-receipt-wait-" "" in
  let store =
    Keeper_chat_operation_store.open_or_create ~path:(Filename.concat directory Keeper_chat_operation_store.database_file) |> store_ok
  in
  Fun.protect
    ~finally:(fun () ->
      Keeper_chat_operation_store.close store |> store_ok;
      Fs_compat.remove_tree directory)
    (fun () -> f store)
;;

let awaited = "request-awaited"
let other_request = "request-other"

let obligation request_id state =
  Execution.receipt_obligation ~request_id ~state |> string_ok
;;

let checkpoint () =
  let trace_id = Keeper_id.Trace_id.of_string "receipt-wait-trace" |> string_ok in
  match
    Keeper_checkpoint_ref.of_persisted
      ~trace_id
      ~turn_count:3
      ~sha256:(Agent_core_sha256.digest_string "checkpoint bytes")
  with
  | Ok reference -> reference
  | Error _ -> fail "checkpoint fixture rejected"
;;

let operation_id name = Chat.Operation_id.of_string name |> string_ok
let input = `Assoc [ "kind", `String "test_turn"; "message", `String "wait for a request" ]

let submit store ~now name =
  ignore
    (Keeper_chat_operation_queue.submit
       store
       ~now
       ~operation_id:(operation_id name)
       ~source:(`Assoc [ "kind", `String "direct" ])
       ~input
     |> store_ok)
;;

let claim store ~now =
  match Keeper_chat_operation_queue.claim_next store ~now |> store_ok with
  | Some operation -> operation
  | None -> fail "no operation was claimable"
;;

let defer_batch store ~now (operation : Chat.t) receipt_waits =
  Keeper_chat_checkpoint_wait.defer_direct_checkpoint
    ~receipt_waits
    store
    ~now
    ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest
    ~checkpoint:(Execution.Agent_core (checkpoint ()))
;;

let defer store ~now operation request_id state =
  defer_batch store ~now operation [obligation request_id state]
;;

let owner_of store request_id =
  let owners = Keeper_chat_receipts.inspect_receipt_owners ~path:(Keeper_chat_operation_store.path store) |> store_ok in
  Keeper_chat_receipts.receipt_owner owners ~request_id
;;

let current_task store (operation : Chat.t) =
  let row =
    match Keeper_chat_operation_store.get store operation.operation_id |> store_ok with
    | Some row -> row
    | None -> fail "the operation disappeared"
  in
  let obligations =
    match Keeper_chat_execution_record.semantic_get store (Scope.direct_operation operation.operation_id) |> semantic_ok with
    | Some execution -> execution.receipt_obligations
    | None -> []
  in
  Wait.task row.state (Wait.awaiting obligations)
;;

(* The task under test is the only operation in the store. *)
let build store task =
  submit store ~now:1. "target";
  let target = Option.get (Keeper_chat_operation_store.get store (operation_id "target") |> store_ok) in
  match (task : Wait.task) with
  | Wait.Queued -> target
  | Wait.Cancelled ->
    ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:2. ~operation_id:target.operation_id |> store_ok);
    target
  | Wait.Running ->
    ignore (claim store ~now:2.);
    target
  | Wait.Succeeded ->
    ignore (claim store ~now:2.);
    ignore
      (Keeper_chat_operation_settlement.succeed_running store ~now:3. ~operation_id:target.operation_id ~outcome_ref:"done"
       |> store_ok);
    target
  | Wait.Failed ->
    ignore (claim store ~now:2.);
    ignore
      (Keeper_chat_operation_settlement.fail_running
         store
         ~now:3.
         ~operation_id:target.operation_id
         ~kind:Chat.Turn_exception
         ~detail:"the turn failed"
         ~outcome_ref:None
       |> store_ok);
    target
  | Wait.Waiting ->
    let claimed = claim store ~now:2. in
    ignore (defer store ~now:3. claimed awaited Execution.Pending |> store_ok);
    target
  | Wait.Ready ->
    let claimed = claim store ~now:2. in
    ignore
      (defer store ~now:3. claimed awaited (Execution.Arrived Execution.Receipt_in_outbox)
       |> store_ok);
    target
;;

(* The table's Restart ends a Running request. Of the requests a restart
   finds, that is the one whose lost run nobody may repeat: here it stopped
   inside a call whose effect is unknown. *)
let leave_an_unknown_effect store (target : Chat.t) =
  let call_id = "019a0010-1000-7000-8000-000000000041" in
  let locator =
    Agent_core.Agent.execution_locator_of_yojson
      (`Assoc [ "version", `Int 1; "run_id", `String "execution-run-receipt-wait" ])
    |> string_ok
  in
  let call =
    Keeper_native_call.create
      ~call_id
      ~runtime_id:"native.primary"
      ~operation_digest:target.execution_digest
      ~api:Keeper_native_call.Continue_from_checkpoint
      ~seed_checkpoint:(checkpoint ())
      ~locator
    |> string_ok
  in
  List.iter
    (fun change ->
       Keeper_chat_native_call.update_direct_native_call
         store
         ~now:9.
         ~operation_id:target.operation_id
         ~execution_digest:target.execution_digest
         change
       |> store_ok)
    [ Keeper_native_call.Bind { observed = Keeper_native_call.No_native_call; call }
    ; Keeper_native_call.Terminal
        { call_id; disposition = Keeper_native_call.unknown_effect_disposition }
    ]
;;

type answer =
  | Accepted
  | Refused

(* Applies [event] to [target] through the store function the table names. *)
let apply store (target : Chat.t) event =
  match (event : Wait.event) with
  | Wait.Claim ->
    (match Keeper_chat_operation_queue.claim_next store ~now:10. |> store_ok with
     | Some _ -> Accepted
     | None -> Refused)
  | Wait.Wait presence ->
    let state =
      match presence with
      | Wait.Receipt_written -> Execution.Arrived Execution.Receipt_in_outbox
      | Wait.Receipt_not_written -> Execution.Pending
    in
    (* A different request, so the call is a new Wait and not the repeat of the
       earlier commit that the store confirms. *)
    (match defer store ~now:10. target other_request state with
     | Ok _ -> Accepted
     | Error _ -> Refused)
  | Wait.Resolve ->
    ignore
      (Keeper_chat_receipts.resolve_receipt
         store
         ~now:10.
         ~request_id:awaited
         ~resolution:Execution.Receipt_in_outbox
       |> store_ok);
    Accepted
  | Wait.Complete ->
    (match
       Keeper_chat_operation_settlement.succeed_running store ~now:10. ~operation_id:target.operation_id ~outcome_ref:"done"
     with
     | Ok _ -> Accepted
     | Error _ -> Refused)
  | Wait.Fail ->
    (match
       Keeper_chat_operation_settlement.fail_running
         store
         ~now:10.
         ~operation_id:target.operation_id
         ~kind:Chat.Turn_exception
         ~detail:"the turn failed"
         ~outcome_ref:None
     with
     | Ok _ -> Accepted
     | Error _ -> Refused)
  | Wait.Cancel ->
    (match Keeper_chat_operation_settlement.cancel_queued store ~now:10. ~operation_id:target.operation_id with
     | Ok _ -> Accepted
     | Error _ -> Refused)
  | Wait.Restart ->
    if current_task store target = Wait.Running then leave_an_unknown_effect store target;
    ignore
      (Keeper_chat_operation_settlement.settle_running_without_executor store ~cause:Keeper_chat_operation_settlement.After_process_restart ~now:10.
       |> store_ok);
    Accepted
;;

let outcome_to_string = function
  | Wait.Moves_to task -> "moves to " ^ Wait.task_to_string task
  | Wait.Stays -> "stays"
  | Wait.Rejected -> "rejected"
;;

let outcome = testable (fun fmt value -> Format.pp_print_string fmt (outcome_to_string value)) ( = )

let test_pair task event () =
  with_store (fun store ->
    let target = build store task in
    check
      string
      "the fixture is in the pair's state"
      (Wait.task_to_string task)
      (Wait.task_to_string (current_task store target));
    let answer = apply store target event in
    let after = current_task store target in
    let observed =
      match answer with
      | Refused ->
        check
          string
          "a refused event leaves the task where it was"
          (Wait.task_to_string task)
          (Wait.task_to_string after);
        Wait.Rejected
      | Accepted -> if after = task then Wait.Stays else Wait.Moves_to after
    in
    check outcome "the store does what the table says" (Wait.step task event) observed)
;;

(* The invariants of RFC 3.5, checked on the store rather than the table. *)

let test_one_request_has_one_owner () =
  with_store (fun store ->
    submit store ~now:1. "first";
    let first = claim store ~now:2. in
    ignore (defer store ~now:3. first awaited Execution.Pending |> store_ok);
    submit store ~now:4. "second";
    let second = claim store ~now:5. in
    (match defer store ~now:6. second awaited Execution.Pending with
     | Error _ -> ()
     | Ok _ -> fail "a request that another task owns was owned twice");
    check string "the second task still runs" "running" (Chat.state_to_string (Option.get (Keeper_chat_operation_store.get store second.operation_id |> store_ok)).state);
    check string "the first task still waits" "waiting" (Wait.task_to_string (current_task store first)))
;;

let test_batch_conflict_and_release () =
  with_store (fun store ->
    submit store ~now:1. "first";
    let first = claim store ~now:2. in
    let held = obligation awaited Execution.Pending in
    ignore (defer_batch store ~now:3. first [held] |> store_ok);
    submit store ~now:4. "second";
    let second = claim store ~now:5. in
    let a = Scope.direct_operation first.operation_id in
    let b = Scope.direct_operation second.operation_id in
    let batch = [obligation other_request Execution.Pending; held] in
    let before = Keeper_chat_execution_record.semantic_get store b |> semantic_ok in
    (match defer_batch store ~now:6. second batch with
     | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
     | Ok _ | Error _ -> fail "a later conflict must refuse the entire wait");
    check bool "no partial execution commit" true (before = (Keeper_chat_execution_record.semantic_get store b |> semantic_ok));
    check bool "first request of refused batch stays free" true (owner_of store other_request = None);
    let owner = owner_of store awaited in
    check bool "patrol cannot take a held receipt" false (Wait.visible_to ~viewer:None ~owner);
    check bool "owner alone can see it" true (Wait.visible_to ~viewer:(Some a) ~owner);
    check bool "other execution cannot see it" false (Wait.visible_to ~viewer:(Some b) ~owner);
    ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:7. ~operation_id:first.operation_id |> store_ok);
    check bool "cancellation releases the request" true (owner_of store awaited = None);
    ignore (defer_batch store ~now:8. second batch |> store_ok);
    List.iter (fun request_id ->
      check bool "all held by the second execution" true
        (Option.equal Scope.equal (Some b) (owner_of store request_id))) [other_request; awaited];
    let resolve now request_id resolution =
      Keeper_chat_receipts.resolve_receipt store ~now ~request_id ~resolution |> store_ok
    in
    check bool "first arrival" true
      (resolve 9. awaited Execution.Source_lost = Keeper_chat_receipts.Receipt_resolved);
    check bool "still waiting for other request" true (current_task store second = Wait.Waiting);
    let after = Keeper_chat_execution_record.semantic_get store b |> semantic_ok in
    check bool "late notice" true
      (resolve 10. awaited Execution.Receipt_in_outbox = Keeper_chat_receipts.Receipt_already_arrived);
    check bool "first resolution and revision unchanged" true
      (after = (Keeper_chat_execution_record.semantic_get store b |> semantic_ok));
    check bool "last one arrives" true
      (resolve 11. other_request Execution.Receipt_in_outbox = Keeper_chat_receipts.Receipt_resolved);
    check bool "all receipts ready" true (current_task store second = Wait.Ready);
    let reclaimed = claim store ~now:12. in
    check bool "the waiting owner was reclaimed" true
      (Scope.equal b (Scope.direct_operation reclaimed.operation_id));
    (* Claim holds the slot. Only resuming the observed checkpoint starts
       execution, so a crash between the two is still recoverable. *)
    ignore (Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:13. ~operation_id:reclaimed.operation_id
              ~observed:(Execution.Agent_core (checkpoint ())) |> store_ok);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:14. ~operation_id:second.operation_id
              ~outcome_ref:"done" |> store_ok);
    List.iter (fun request_id ->
      check bool "settlement releases each receipt" true (owner_of store request_id = None))
      [other_request; awaited])
;;

let test_a_waiting_task_is_not_claimed_while_another_runs () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    ignore (defer store ~now:3. waiter awaited Execution.Pending |> store_ok);
    submit store ~now:4. "bystander";
    let claimed = claim store ~now:5. in
    check
      string
      "the waiting task is skipped, so the next one runs"
      "bystander"
      (Chat.Operation_id.to_string claimed.operation_id))
;;

let test_a_second_notice_does_not_pull_a_running_task_back () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    ignore (defer store ~now:3. waiter awaited Execution.Pending |> store_ok);
    let first =
      Keeper_chat_receipts.resolve_receipt store ~now:4. ~request_id:awaited ~resolution:Execution.Receipt_in_outbox
      |> store_ok
    in
    check bool "the first notice resolves it" true (first = Keeper_chat_receipts.Receipt_resolved);
    ignore (claim store ~now:5.);
    check string "the task runs" "running" (Wait.task_to_string (current_task store waiter));
    let second =
      Keeper_chat_receipts.resolve_receipt store ~now:6. ~request_id:awaited ~resolution:Execution.Receipt_in_outbox
      |> store_ok
    in
    check bool "the second notice finds it already arrived" true (second = Keeper_chat_receipts.Receipt_already_arrived);
    check string "the task still runs" "running" (Wait.task_to_string (current_task store waiter)))
;;

let test_a_notice_for_an_unowned_request_changes_nothing () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    ignore (defer store ~now:3. waiter awaited Execution.Pending |> store_ok);
    let answer =
      Keeper_chat_receipts.resolve_receipt store ~now:4. ~request_id:other_request ~resolution:Execution.Receipt_in_outbox
      |> store_ok
    in
    check bool "nobody owns that request" true (answer = Keeper_chat_receipts.Receipt_without_owner);
    check string "the waiting task keeps waiting" "waiting" (Wait.task_to_string (current_task store waiter)))
;;

let test_a_source_lost_notice_makes_the_task_ready_like_a_receipt () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    ignore (defer store ~now:3. waiter awaited Execution.Pending |> store_ok);
    ignore
      (Keeper_chat_receipts.resolve_receipt store ~now:4. ~request_id:awaited ~resolution:Execution.Source_lost
       |> store_ok);
    check string "the task is ready" "ready" (Wait.task_to_string (current_task store waiter));
    let execution =
      Option.get (Keeper_chat_execution_record.semantic_get store (Scope.direct_operation waiter.operation_id) |> semantic_ok)
    in
    check
      bool
      "the entry says the source was lost"
      true
      (List.map
         (fun (entry : Execution.receipt_obligation) -> entry.request_id, entry.state)
         execution.receipt_obligations
       = [ awaited, Execution.Arrived Execution.Source_lost ]))
;;

let test_waiting_again_on_a_received_request_does_not_wait () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    ignore (defer store ~now:3. waiter awaited Execution.Pending |> store_ok);
    ignore
      (Keeper_chat_receipts.resolve_receipt store ~now:4. ~request_id:awaited ~resolution:Execution.Receipt_in_outbox
       |> store_ok);
    ignore (claim store ~now:5.);
    ignore
      (Keeper_chat_checkpoint_wait.resume_direct_checkpoint
         store
         ~now:6.
         ~operation_id:waiter.operation_id
         ~observed:(Execution.Agent_core (checkpoint ()))
       |> store_ok);
    (* The resumed turn asks to wait for the same request again. The receipt is
       still in the outbox until a turn completes, so it is not pending. *)
    ignore (defer store ~now:7. waiter awaited Execution.Pending |> store_ok);
    check string "the task is ready, not waiting" "ready" (Wait.task_to_string (current_task store waiter));
    let execution =
      Option.get (Keeper_chat_execution_record.semantic_get store (Scope.direct_operation waiter.operation_id) |> semantic_ok)
    in
    check int "one entry" 1 (List.length execution.receipt_obligations))
;;

(* The table's Running row is a task whose request ends with its run. A running
   task that was claimed from a retained checkpoint still holds that
   continuation, so a restart queues it again with its entry kept and the same
   claim resumes it. *)
let test_a_restart_queues_a_running_task_that_holds_a_continuation () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    ignore (defer store ~now:3. waiter awaited Execution.Pending |> store_ok);
    ignore
      (Keeper_chat_receipts.resolve_receipt store ~now:4. ~request_id:awaited ~resolution:Execution.Receipt_in_outbox
       |> store_ok);
    ignore (claim store ~now:5.);
    check string "the task runs from its checkpoint" "running"
      (Wait.task_to_string (current_task store waiter));
    ignore
      (Keeper_chat_operation_settlement.settle_running_without_executor store ~cause:Keeper_chat_operation_settlement.After_process_restart ~now:6.
       |> store_ok);
    check string "a restart queues it again, ready" "ready"
      (Wait.task_to_string (current_task store waiter));
    let execution =
      Option.get (Keeper_chat_execution_record.semantic_get store (Scope.direct_operation waiter.operation_id) |> semantic_ok)
    in
    check bool "the entry is kept" true
      (List.map
         (fun (entry : Execution.receipt_obligation) -> entry.request_id, entry.state)
         execution.receipt_obligations
       = [ awaited, Execution.Arrived Execution.Receipt_in_outbox ]);
    check string "the same task is claimed again" "waiter"
      (Chat.Operation_id.to_string (claim store ~now:7.).operation_id);
    ignore (Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:8. ~operation_id:waiter.operation_id
              ~observed:(Execution.Agent_core (checkpoint ())) |> store_ok);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:9. ~operation_id:waiter.operation_id
              ~outcome_ref:"done" |> store_ok);
    check bool "finished after requeue" true (current_task store waiter = Wait.Succeeded);
    check bool "all requests released" true (owner_of store awaited = None))
;;

let test_restart_during_a_two_receipt_turn () =
  with_store (fun store ->
    submit store ~now:1. "waiter";
    let waiter = claim store ~now:2. in
    let operation_id = waiter.operation_id in
    let scope = Scope.direct_operation operation_id in
    let restart now =
      ignore (Keeper_chat_operation_settlement.settle_running_without_executor store ~cause:Keeper_chat_operation_settlement.After_process_restart ~now
              |> store_ok)
    in
    let check_owners expected =
      List.iter (fun request_id ->
        check bool "both entries retain the same owner" true
          (Option.equal Scope.equal expected (owner_of store request_id))) [awaited; other_request]
    in
    ignore (defer_batch store ~now:3. waiter
              [obligation awaited Execution.Pending; obligation other_request Execution.Pending]
            |> store_ok);
    ignore (Keeper_chat_receipts.resolve_receipt store ~now:4. ~request_id:awaited ~resolution:Execution.Source_lost
            |> store_ok);
    restart 5.;
    check_owners (Some scope);
    check bool "one outstanding receipt still blocks" true
      ((Keeper_chat_operation_queue.claim_next store ~now:6. |> store_ok) = None);
    ignore (Keeper_chat_receipts.resolve_receipt store ~now:7. ~request_id:other_request
              ~resolution:Execution.Receipt_in_outbox |> store_ok);
    ignore (claim store ~now:8.);
    restart 9.;
    check bool "claimed checkpoint is still available" true (current_task store waiter = Wait.Ready);
    check_owners (Some scope);
    ignore (claim store ~now:10.);
    ignore (Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:11. ~operation_id
              ~observed:(Execution.Agent_core (checkpoint ())) |> store_ok);
    (* The run used the checkpoint up, so the request takes its input again. It
       still owns both receipts: its next run is the one that reads them. *)
    restart 12.;
    check bool "the request is back in the queue" true (current_task store waiter = Wait.Ready);
    check_owners (Some scope);
    check bool "a late delivery changes nothing" true
      ((Keeper_chat_receipts.resolve_receipt store ~now:13. ~request_id:awaited
          ~resolution:Execution.Receipt_in_outbox |> store_ok) = Keeper_chat_receipts.Receipt_already_arrived);
    check string "the same request is claimed again" "waiter"
      (Chat.Operation_id.to_string (claim store ~now:14.).operation_id);
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:15. ~operation_id ~outcome_ref:"done"
            |> store_ok);
    check_owners None)
;;

let test_last_receipt_releases_behind_waiting_input () = with_store (fun store ->
  submit store ~now:1. "waiter";
  let waiter=claim store ~now:2. in
  let saved=Execution.Agent_core (checkpoint ()) in
  let queued=Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:3.
    ~operation_id:waiter.operation_id ~execution_digest:waiter.execution_digest
    ~checkpoint:saved ~receipt_waits:[obligation awaited Execution.Pending;obligation other_request Execution.Pending]
    |> store_ok in
  let resolve now request_id = Keeper_chat_receipts.resolve_receipt store ~now ~request_id
    ~resolution:Execution.Receipt_in_outbox |> store_ok |> ignore in
  resolve 4. awaited;
  check bool "first receipt leaves original blocked" true (Keeper_chat_operation_queue.claim_next store ~now:5. |> store_ok=None);
  let after_first=Keeper_chat_operation_store.get store waiter.operation_id |> store_ok |> Option.get in
  check int64 "partial release keeps queue position" queued.sequence after_first.sequence;
  submit store ~now:6. "bystander";
  resolve 7. other_request;
  submit store ~now:8. "third";
  resolve 9. other_request;
  let run now name =
    let row=claim store ~now in
    check string "last receipt preserves durable queue order" name (Chat.Operation_id.to_string row.operation_id) in
  run 10. "bystander";
  Keeper_chat_operation_settlement.succeed_running store ~now:11. ~operation_id:(operation_id "bystander") ~outcome_ref:"bystander result" |> store_ok |> ignore;
  run 12. "waiter";
  Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:13. ~operation_id:waiter.operation_id ~observed:saved |> store_ok;
  Keeper_chat_operation_settlement.succeed_running store ~now:14. ~operation_id:waiter.operation_id ~outcome_ref:"original result" |> store_ok |> ignore;
  run 15. "third";
  Keeper_chat_operation_settlement.succeed_running store ~now:16. ~operation_id:(operation_id "third") ~outcome_ref:"third result" |> store_ok |> ignore)
;;

let test_claim_and_recovery_are_independent () =
  let module L = Keeper_receipt_wait_state_laws in
  let module A = L.Admission in
  let cases =
    [ A.Plain, true, false; A.Saved, true, true; A.Preparing, false, true
    ; A.Binding, false, false; A.Await_input, false, false
    ; A.Gate false, false, true; A.Gate true, true, true
    ; A.Retry true, false, true; A.Retry false, true, true
    ; A.Restart_input true, false, true; A.Restart_input false, true, true ]
  in
  List.iteri (fun index (phase, allowed, saved) ->
    let label field = Printf.sprintf "phase %d %s" index field in
    check bool (label "keeps a running continuation") saved (A.retain phase);
    check bool (label "pending blocks") false (A.claimable L.Aw_receipt_pending phase);
    check bool (label "after arrival") allowed (A.claimable L.Aw_receipts_arrived phase);
    check bool (label "no receipt history") allowed (A.claimable L.Aw_no_receipts phase);
    check bool (label "partial release") allowed (A.release_at_tail false allowed);
    check bool (label "redelivery keeps position") false (A.release_at_tail allowed allowed))
    cases
;;

let test_exhaustive_56_step_and_15_task_projection_oracle () =
  let expected_all_tasks =
    [ Wait.Queued
    ; Wait.Waiting
    ; Wait.Ready
    ; Wait.Running
    ; Wait.Succeeded
    ; Wait.Failed
    ; Wait.Cancelled
    ]
  in
  let expected_all_events =
    [ Wait.Claim
    ; Wait.Wait Wait.Receipt_written
    ; Wait.Wait Wait.Receipt_not_written
    ; Wait.Resolve
    ; Wait.Complete
    ; Wait.Fail
    ; Wait.Cancel
    ; Wait.Restart
    ]
  in
  check
    (list string)
    "all_tasks exact elements and order"
    (List.map Wait.task_to_string expected_all_tasks)
    (List.map Wait.task_to_string Wait.all_tasks);
  check bool "all_tasks structural equality" true (Wait.all_tasks = expected_all_tasks);
  check
    (list string)
    "all_events exact elements and order"
    (List.map Wait.event_to_string expected_all_events)
    (List.map Wait.event_to_string Wait.all_events);
  check bool "all_events structural equality" true (Wait.all_events = expected_all_events);
  let expected_step (task : Wait.task) (event : Wait.event) : Wait.outcome =
    match task, event with
    | Wait.Queued, Wait.Claim -> Wait.Moves_to Wait.Running
    | Wait.Queued, Wait.Cancel -> Wait.Moves_to Wait.Cancelled
    | Wait.Queued, (Wait.Resolve | Wait.Restart) -> Wait.Stays
    | Wait.Queued, (Wait.Wait _ | Wait.Complete | Wait.Fail) -> Wait.Rejected
    | Wait.Waiting, Wait.Resolve -> Wait.Moves_to Wait.Ready
    | Wait.Waiting, Wait.Cancel -> Wait.Moves_to Wait.Cancelled
    | Wait.Waiting, Wait.Restart -> Wait.Stays
    | Wait.Waiting, (Wait.Claim | Wait.Wait _ | Wait.Complete | Wait.Fail) -> Wait.Rejected
    | Wait.Ready, Wait.Claim -> Wait.Moves_to Wait.Running
    | Wait.Ready, Wait.Cancel -> Wait.Moves_to Wait.Cancelled
    | Wait.Ready, (Wait.Resolve | Wait.Restart) -> Wait.Stays
    | Wait.Ready, (Wait.Wait _ | Wait.Complete | Wait.Fail) -> Wait.Rejected
    | Wait.Running, Wait.Wait Wait.Receipt_written -> Wait.Moves_to Wait.Ready
    | Wait.Running, Wait.Wait Wait.Receipt_not_written -> Wait.Moves_to Wait.Waiting
    | Wait.Running, Wait.Resolve -> Wait.Stays
    | Wait.Running, Wait.Complete -> Wait.Moves_to Wait.Succeeded
    | Wait.Running, Wait.Fail -> Wait.Moves_to Wait.Failed
    | Wait.Running, Wait.Restart -> Wait.Moves_to Wait.Failed
    | Wait.Running, (Wait.Claim | Wait.Cancel) -> Wait.Rejected
    | (Wait.Succeeded | Wait.Failed | Wait.Cancelled), (Wait.Resolve | Wait.Restart) ->
      Wait.Stays
    | ( (Wait.Succeeded | Wait.Failed | Wait.Cancelled)
      , (Wait.Claim | Wait.Wait _ | Wait.Complete | Wait.Fail | Wait.Cancel) ) ->
      Wait.Rejected
  in
  let checked_cells = ref 0 in
  List.iter
    (fun task ->
      List.iter
        (fun event ->
          incr checked_cells;
          let label =
            Printf.sprintf "step(%s, %s)" (Wait.task_to_string task) (Wait.event_to_string event)
          in
          check outcome label (expected_step task event) (Wait.step task event))
        expected_all_events)
    expected_all_tasks;
  check int "all 56 step cells checked" 56 !checked_cells;
  let sample_failure : Chat.failure =
    { kind = Chat.Turn_exception; detail = "boom"; outcome_ref = None; issue = None }
  in
  let op_states : (string * Chat.state * (Wait.awaiting -> Wait.task)) list =
    [ ( "queued"
      , Chat.Queued
      , function
        | Wait.No_receipts -> Wait.Queued
        | Wait.Receipt_pending -> Wait.Waiting
        | Wait.Receipts_arrived -> Wait.Ready )
    ; "running", Chat.Running { started_at = 1. }, (fun _ -> Wait.Running)
    ; ( "succeeded"
      , Chat.Succeeded { completed_at = 2.; outcome_ref = "ok" }
      , fun _ -> Wait.Succeeded )
    ; "failed", Chat.Failed { completed_at = 3.; failure = sample_failure }, (fun _ -> Wait.Failed)
    ; "cancelled", Chat.Cancelled { completed_at = 4. }, (fun _ -> Wait.Cancelled)
    ]
  in
  let all_awaitings =
    [ "no_receipts", Wait.No_receipts
    ; "receipt_pending", Wait.Receipt_pending
    ; "receipts_arrived", Wait.Receipts_arrived
    ]
  in
  let checked_projections = ref 0 in
  List.iter
    (fun (name, op_state, expected_fn) ->
      List.iter
        (fun (aw_name, aw) ->
          incr checked_projections;
          check
            string
            (Printf.sprintf "task(%s, %s)" name aw_name)
            (Wait.task_to_string (expected_fn aw))
            (Wait.task_to_string (Wait.task op_state aw)))
        all_awaitings)
    op_states;
  check int "all 15 task projections checked" 15 !checked_projections
;;

let test_awaiting_obligation_lists_and_source_lost_equivalence () =
  let states =
    [ Execution.Pending
    ; Execution.Arrived Execution.Receipt_in_outbox
    ; Execution.Arrived Execution.Source_lost
    ]
  in
  let rec lists_of_len n =
    if n = 0
    then [ [] ]
    else
      let tails = lists_of_len (n - 1) in
      List.concat_map (fun st -> List.map (fun tl -> st :: tl) tails) states
  in
  let all_lists =
    lists_of_len 0 @ lists_of_len 1 @ lists_of_len 2 @ lists_of_len 3
  in
  check int "40 obligation lists of length 0..3" 40 (List.length all_lists);
  let swap_resolution = function
    | Execution.Pending -> Execution.Pending
    | Execution.Arrived Execution.Receipt_in_outbox ->
      Execution.Arrived Execution.Source_lost
    | Execution.Arrived Execution.Source_lost ->
      Execution.Arrived Execution.Receipt_in_outbox
  in
  let to_obligations sts =
    List.mapi
      (fun idx st -> obligation (Printf.sprintf "req-%d" idx) st)
      sts
  in
  List.iter
    (fun sts ->
      let obs = to_obligations sts in
      let expected =
        match sts with
        | [] -> Wait.No_receipts
        | _ :: _ ->
          if List.exists (fun st -> st = Execution.Pending) sts
          then Wait.Receipt_pending
          else Wait.Receipts_arrived
      in
      check bool "derive_awaiting matches list characterization" true (Wait.awaiting obs = expected);
      let swapped = to_obligations (List.map swap_resolution sts) in
      check
        bool
        "Receipt_in_outbox <-> Source_lost invariance"
        true
        (Wait.awaiting obs = Wait.awaiting swapped))
    all_lists
;;

let test_terminal_absorption_and_moves_to_irreflexive () =
  let is_terminal = function
    | Wait.Succeeded | Wait.Failed | Wait.Cancelled -> true
    | Wait.Queued | Wait.Waiting | Wait.Ready | Wait.Running -> false
  in
  let expected_stays (task : Wait.task) (event : Wait.event) =
    match task, event with
    | ( ( Wait.Queued
        | Wait.Ready
        | Wait.Running
        | Wait.Succeeded
        | Wait.Failed
        | Wait.Cancelled )
      , Wait.Resolve ) -> true
    | ( ( Wait.Queued
        | Wait.Waiting
        | Wait.Ready
        | Wait.Succeeded
        | Wait.Failed
        | Wait.Cancelled )
      , Wait.Restart ) -> true
    | Wait.Waiting, Wait.Resolve -> false
    | Wait.Running, Wait.Restart -> false
    | ( ( Wait.Queued
        | Wait.Waiting
        | Wait.Ready
        | Wait.Running
        | Wait.Succeeded
        | Wait.Failed
        | Wait.Cancelled )
      , (Wait.Claim | Wait.Wait _ | Wait.Complete | Wait.Fail | Wait.Cancel) ) -> false
  in
  List.iter
    (fun task ->
      List.iter
        (fun event ->
          let outcome = Wait.step task event in
          (match outcome with
           | Wait.Moves_to next ->
             check bool "Moves_to is irreflexive" true (next <> task);
             check bool "terminal states never return Moves_to" false (is_terminal task)
           | Wait.Stays | Wait.Rejected -> ());
          check bool "Stays characterization" (expected_stays task event) (outcome = Wait.Stays))
        Wait.all_events)
    Wait.all_tasks
;;

let () =
  let pairs =
    List.concat_map
      (fun task ->
         List.map
           (fun event ->
              test_case
                (Wait.task_to_string task ^ ", " ^ Wait.event_to_string event)
                `Quick
                (test_pair task event))
           Wait.all_events)
      Wait.all_tasks
  in
  run
    "keeper_receipt_wait_matrix"
    [ "table", pairs
    ; ( "invariants"
      , [ test_case "last receipt releases behind waiting input once" `Quick test_last_receipt_releases_behind_waiting_input
        ; test_case "one request has one owner" `Quick test_one_request_has_one_owner
        ; test_case "conflicting batch, cancellation and late receipts" `Quick
            test_batch_conflict_and_release
        ; test_case
            "a waiting task is not claimed while another runs"
            `Quick
            test_a_waiting_task_is_not_claimed_while_another_runs
        ; test_case
            "a second notice does not pull a running task back"
            `Quick
            test_a_second_notice_does_not_pull_a_running_task_back
        ; test_case
            "a notice for an unowned request changes nothing"
            `Quick
            test_a_notice_for_an_unowned_request_changes_nothing
        ; test_case
            "a source lost notice readies the task like a receipt"
            `Quick
            test_a_source_lost_notice_makes_the_task_ready_like_a_receipt
        ; test_case
            "waiting again on a received request does not wait"
            `Quick
            test_waiting_again_on_a_received_request_does_not_wait
        ; test_case
            "a restart queues a running task that holds a continuation"
            `Quick
            test_a_restart_queues_a_running_task_that_holds_a_continuation
        ; test_case "restart before and after consuming a checkpoint" `Quick
            test_restart_during_a_two_receipt_turn
        ] )
    ; ( "laws"
      , [ test_case "receipt and recovery phase product" `Quick
            test_claim_and_recovery_are_independent
        ; test_case
            "exhaustive 56-cell step and 15-cell task projection oracle"
            `Quick
            test_exhaustive_56_step_and_15_task_projection_oracle
        ; test_case
            "awaiting obligation lists (len 0..3) and Source_lost equivalence"
            `Quick
            test_awaiting_obligation_lists_and_source_lost_equivalence
        ; test_case
            "terminal absorption, Moves_to irreflexivity, and Stays iff"
            `Quick
            test_terminal_absorption_and_moves_to_irreflexive
        ] )
    ]
;;
