open Alcotest
module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution
module Scope = Keeper_execution_scope_id
module Native = Keeper_native_call
module Agent = Agent_core.Agent
let ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
let value = function Ok value -> value | Error detail -> fail detail
let rejected label = function Ok _ -> fail label | Error _ -> ()
let call_id = "019a0010-1000-7000-8000-000000000001"
let next_call_id = "019a0010-1000-7000-8000-000000000002"
let operation_id = Operation.Operation_id.of_string "native-owned-operation" |> value
let locator call_id = Agent.execution_locator_of_yojson
  (`Assoc ["version", `Int 1; "run_id", `String ("execution-run-" ^ call_id)]) |> value
let checkpoint_of_bytes ~turn_count bytes =
  Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "native-trace" |> value)
    ~turn_count ~sha256:(Agent_core_sha256.hex (string_of_int bytes))
  |> function Ok reference -> reference | Error _ -> fail "checkpoint fixture"
let checkpoint turn_count = checkpoint_of_bytes ~turn_count turn_count
let make_call ?(id=call_id) ?(seed=1) operation = Native.create ~call_id:id ~runtime_id:"native.primary"
  ~operation_digest:operation.Operation.execution_digest
  ~api:(Native.New_input {seed_message_count=3}) ~seed_checkpoint:(checkpoint seed) ~locator:(locator id) |> value
let submit store operation_id text =
  ignore (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id
    ~source:(`Assoc ["kind", `String "fixture"])
    ~input:(`Assoc ["text", `String text; "metadata", `Assoc ["speaker", `String "operator"]]) |> ok)
let claim store = match Keeper_chat_operation_queue.claim_next store ~now:2. |> ok with
  | Some operation -> operation | None -> fail "no operation claimed"
let with_store ?(before = fun _store -> ()) f =
  let directory = Filename.temp_dir "native-call-owner" "" in
  let path = Filename.concat directory Keeper_chat_operation_store.For_testing.database_file in
  let store = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result)) (fun () ->
    before store;
    submit store operation_id "original input";
    let operation = claim store in
    check bool "the native operation is claimed" true
      (Operation.Operation_id.equal operation.operation_id operation_id);
    f path store operation)
let mutate store operation change = Keeper_chat_native_call.update_direct_native_call store ~now:3. ~operation_id
  ~execution_digest:operation.Operation.execution_digest change
let commit store operation change = mutate store operation change |> ok
let read store = Keeper_chat_native_call.direct_native_call store ~operation_id |> ok
let bind store operation call = commit store operation (Native.Bind {observed=Native.No_native_call; call})
let with_reopened path store f =
  Keeper_chat_operation_store.close store |> ok;
  let reopened = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened : (unit, Keeper_chat_operation_store.error) result)) (fun () -> f reopened)
(* Called off, so a restart does not go on from it. *)
let disposition recovery = {Agent.outcome=Agent.Terminal_cancelled; recovery}
let refused_by_the_model = {Agent.outcome=Agent.Terminal_failed; recovery=Agent.Retire}
let terminal store operation recovery =
  commit store operation (Native.Terminal {call_id; disposition=disposition recovery})

(* [get] projects the leader onto its members. Read each failed row itself. *)
let check_failures store ~kind ~issue ids =
  let stored (operation : Operation.t) =
    match operation.state with
    | Operation.Failed {failure; _} ->
      check string "failure kind" (Operation.failure_kind_to_string kind)
        (Operation.failure_kind_to_string failure.kind);
      check (option string) "stored issue" (Option.map Connector_notice.to_wire issue)
        (Option.map Connector_notice.to_wire failure.issue);
      Operation.Operation_id.to_string operation.operation_id
    | _ -> fail "expected a failed operation"
  in
  check (list string) "failed operations" (List.map Operation.Operation_id.to_string ids)
    (List.map stored (Keeper_chat_operation_store.list_failed store |> ok))

let check_restart_receipts test =
  List.iter (fun (recovery, issue) -> with_store (test recovery issue))
    [ Agent.Retire, None
    ; Agent.Operator_repair_required Agent.Effect_outcome_unknown, Some Connector_laws.Check_effect
    ]

let test_startup_defers_active_until_journal_observed () = with_store @@ fun _path store operation ->
  let call = make_call operation in
  bind store operation call;
  let original = Keeper_chat_operation_store.get store operation_id |> ok in
  let initial = Keeper_chat_operation_settlement.running_native_calls store |> ok in
  let defer () = Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:[] ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok in
  check int "first stage does not interrupt the active request" 0 (List.length (defer ()));
  check int "repeating the first stage still preserves it" 0 (List.length (defer ()));
  check bool "all original request fields survive before runtime readiness" true
    (original = (Keeper_chat_operation_store.get store operation_id |> ok));
  check bool "the exact active call survives" true (Native.equal_state (Native.Active call) (read store));
  check bool "deferred work cannot be claimed" true (Option.is_none (Keeper_chat_operation_queue.claim_next store ~now:5. |> ok));
  check int "deferred work is absent from failed projections" 0 (List.length (Keeper_chat_operation_store.list_failed store |> ok));
  let after = Keeper_chat_operation_settlement.running_native_calls store |> ok in
  check bool "deferral does not change semantic revision" true
    (List.map (fun (snapshot : Keeper_chat_operation_settlement.restart_native_call) -> snapshot.execution_revision) initial
     = List.map (fun (snapshot : Keeper_chat_operation_settlement.restart_native_call) -> snapshot.execution_revision) after);
  ignore (Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun snapshot -> snapshot, Ok None) initial)
    ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:6. |> ok);
  check bool "actual nonterminal observation releases the original resume" true
    (Option.is_some (Keeper_chat_operation_queue.claim_next store ~now:7. |> ok))

let test_restart_observation_rejects_changed_call () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  let observed = Keeper_chat_operation_settlement.running_native_calls store |> ok in
  commit store operation (Native.Checkpoint {call_id; observed=checkpoint 1; checkpoint=checkpoint 2});
  let current = read store in
  let original = Keeper_chat_operation_store.get store operation_id |> ok in
  Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun snapshot -> snapshot, Ok (Some (disposition Agent.Retire))) observed)
    ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4.
  |> rejected "a stale native checkpoint/revision was accepted";
  check bool "rejection preserves the current call" true (Native.equal_state current (read store));
  check bool "rejection preserves the still-running input" true (original = (Keeper_chat_operation_store.get store operation_id |> ok))

let test_restart_observation_cannot_cross_store_handles () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  let observed = Keeper_chat_operation_settlement.running_native_calls store |> ok in
  with_reopened path store @@ fun reopened ->
  let original = Keeper_chat_operation_store.get reopened operation_id |> ok in
  Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun snapshot -> snapshot, Ok (Some (disposition Agent.Retire))) observed)
    ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4.
  |> rejected "a journal observation from a different Store handle was accepted";
  check bool "another handle cannot terminalize the matching original row" true
    (original = (Keeper_chat_operation_store.get reopened operation_id |> ok))

let test_restart_observation_rejects_duplicate_identity () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  let observed = Keeper_chat_operation_settlement.running_native_calls store |> ok in
  let observations = List.map (fun snapshot -> snapshot, Ok (Some (disposition Agent.Retire))) observed in
  let original = Keeper_chat_operation_store.get store operation_id |> ok in
  Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(observations @ observations) ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4.
  |> rejected "duplicate restart observations were accepted";
  check bool "duplicate identity cannot change the original request" true
    (original = (Keeper_chat_operation_store.get store operation_id |> ok))

let test_journal_terminal_gates_active_restart () =
  check_restart_receipts @@ fun recovery issue path store operation ->
  bind store operation (make_call operation);
  with_reopened path store @@ fun reopened ->
  let gated = Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun observed -> observed, Ok (Some (disposition recovery)))
      (Keeper_chat_operation_settlement.running_native_calls reopened |> ok))
    ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok in
  check int "a journal terminal is interrupted at boot" 1 (List.length gated);
  check bool "the journal disposition is recorded on the receipt" true
    (match read reopened with
     | Native.Terminal_unacknowledged (_, actual) -> actual = disposition recovery
     | Native.No_native_call | Native.Active _ | Native.Goes_on _ -> false);
  check bool "a gated call is never dispatched" true (Option.is_none (Keeper_chat_operation_queue.claim_next reopened ~now:5. |> ok));
  check_failures reopened ~kind:Operation.Interrupted_by_restart ~issue [operation_id]

let test_journal_gate_keeps_a_resumable_active_restart () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  with_reopened path store @@ fun reopened ->
  let settled = Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun observed -> observed, Ok None) (Keeper_chat_operation_settlement.running_native_calls reopened |> ok))
    ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok in
  check int "a call without a journal terminal resumes" 0 (List.length settled);
  (match Keeper_chat_operation_queue.claim_next reopened ~now:5. |> ok with
   | Some resumed -> check bool "the same operation resumed" true
       (Operation.Operation_id.equal resumed.operation_id operation.operation_id)
   | None -> fail "the resumable call was interrupted")

(* Nothing read whether the call ended or what it did, so it is not run again:
   the restart closes it as an unknown effect and fails the operation. *)
let test_journal_gate_read_failure_ends_the_operation () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  with_reopened path store @@ fun reopened ->
  let settled = Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun observed -> observed, Error "journal unreadable") (Keeper_chat_operation_settlement.running_native_calls reopened |> ok))
    ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok in
  check int "an unreadable journal interrupts the operation" 1 (List.length settled);
  check bool "the unread call is closed as an unknown effect" true
    (match read reopened with
     | Native.Terminal_unacknowledged (_, disposition) -> disposition = Native.unknown_effect_disposition
     | Native.No_native_call | Native.Active _ | Native.Goes_on _ -> false);
  check bool "the unread call is never dispatched" true (Option.is_none (Keeper_chat_operation_queue.claim_next reopened ~now:5. |> ok));
  check_failures reopened ~kind:Operation.Interrupted_by_restart
    ~issue:(Some Connector_laws.Check_effect) [operation_id];
  check int "no Active call is left for the next start" 0
    (List.length (Keeper_chat_operation_settlement.active_native_calls reopened |> ok))

let test_active_calls_cover_running_and_requeued_operations () = with_store @@ fun _path store operation ->
  let listed () = List.map (fun (call : Native.t) -> call.call_id) (Keeper_chat_operation_settlement.active_native_calls store |> ok) in
  check (list string) "an operation without a call lists none" [] (listed ());
  bind store operation (make_call operation);
  check (list string) "the Active call of a Running operation is listed" [call_id] (listed ());
  check int "a restart without a journal terminal interrupts nothing" 0
    (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok));
  check bool "the restart put the operation back in the queue" true
    (match Keeper_chat_operation_store.get store operation_id |> ok with
     | Some {Operation.state=Operation.Queued; _} -> true
     | Some _ | None -> false);
  check (list string) "the Active call of a requeued operation is still listed" [call_id] (listed ());
  let resumed = match Keeper_chat_operation_queue.claim_next store ~now:5. |> ok with
    | Some operation -> operation
    | None -> fail "the requeued operation was not claimable" in
  commit store resumed (Native.Terminal {call_id; disposition=disposition Agent.Retire});
  check (list string) "a closed call is not listed" [] (listed ())

let test_active_restart_preserves_seed_and_exact_identity () = with_store @@ fun path store operation ->
  let call = make_call operation in
  bind store operation call;
  commit store operation (Native.Checkpoint {call_id; observed=checkpoint 1; checkpoint=checkpoint 2});
  let before = read store in
  with_reopened path store @@ fun reopened ->
  check int "active call is not marked interrupted" 0 (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok));
  let resumed = match Keeper_chat_operation_queue.claim_next reopened ~now:5. |> ok with
    | Some operation -> operation | None -> fail "active operation did not resume" in
  check bool "same operation" true (Operation.Operation_id.equal resumed.operation_id operation.operation_id);
  check bool "same input and metadata" true (resumed.input = operation.input);
  check bool "same durable call" true (Native.equal_state before (read reopened));
  let call = match read reopened with Native.Active call -> call | _ -> fail "lost active call" in
  check bool "original seed is immutable" true (Keeper_checkpoint_ref.equal call.seed_checkpoint (checkpoint 1));
  check bool "latest checkpoint retained" true (Keeper_checkpoint_ref.equal call.checkpoint (checkpoint 2));
  commit reopened resumed (Native.Bind {observed=before; call})

let test_terminal_restart_never_dispatches () =
  check_restart_receipts @@ fun recovery issue path store operation ->
  bind store operation (make_call operation);
  terminal store operation recovery;
  let before = read store in
  with_reopened path store @@ fun reopened ->
  check int "terminal call lacks an Owner receipt" 1 (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok));
  check bool "terminal journal never dispatched" true (Option.is_none (Keeper_chat_operation_queue.claim_next reopened ~now:5. |> ok));
  check bool "terminal evidence survives" true (Native.equal_state before (read reopened));
  check_failures reopened ~kind:Operation.Interrupted_by_restart ~issue [operation_id];
  match Keeper_chat_operation_inspection.inspect_outstanding ~path |> ok with
  | Keeper_chat_operation_inspection.Stored_operations {semantic_executions=[]; _} -> ()
  | Keeper_chat_operation_inspection.Stored_operations _ | Keeper_chat_operation_inspection.Missing_store ->
    fail "the settled execution was still outstanding"

let test_restart_without_native_call () = with_store @@ fun _path store operation ->
  Keeper_chat_preparation_wait.enter_direct_preparation store ~now:3. ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest |> ok;
  ignore (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok);
  check_failures store ~kind:Operation.Interrupted_by_restart ~issue:None [operation_id]

let test_unknown_effect_survives_failure_and_rejects_retry () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  terminal store operation (Agent.Operator_repair_required Agent.Effect_outcome_unknown);
  let observed = read store in
  rejected "unknown effect replaced" (mutate store operation (Native.Bind {observed; call=make_call ~id:next_call_id operation}));
  rejected "unknown effect completed" (Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"not-evidence");
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  ignore (Keeper_chat_operation_settlement.fail_running store ~now:4. ~operation_id ~kind:Operation.Turn_exception
    ~detail:"interrupted" ~outcome_ref:None |> ok);
  check bool "failure retains unknown disposition" true (Native.equal_state observed (read store));
  with_reopened path store @@ fun reopened ->
  check bool "unknown persists across reopen" true (Native.equal_state observed (read reopened));
  check_failures reopened ~kind:Operation.Turn_exception ~issue:(Some Connector_laws.Check_effect) [operation_id];
  check bool "failed operation is not replayed" true (Option.is_none (Keeper_chat_operation_queue.claim_next reopened ~now:5. |> ok))

let test_native_failure_preserves_stronger_evidence () =
  List.iter (fun (issue, expected) -> with_store @@ fun _path store operation ->
    bind store operation (make_call operation);
    terminal store operation (Agent.Operator_repair_required Agent.Effect_outcome_unknown);
    ignore (Keeper_chat_operation_settlement.fail_running ~issue store ~now:4. ~operation_id ~kind:Operation.Turn_exception
      ~detail:"interrupted" ~outcome_ref:None |> ok);
    check_failures store ~kind:Operation.Turn_exception ~issue:(Some expected) [operation_id])
    [ Connector_laws.Explain Connector_laws.Timeout, Connector_laws.Check_effect
    ; Connector_laws.Already_done, Connector_laws.Already_done
    ]

let test_retired_replacement_is_atomic_and_normal_receipt_acknowledges () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  terminal store operation Agent.Retire;
  let observed = read store in
  let call = make_call ~id:next_call_id operation in
  rejected "stale terminal replacement" (mutate store operation (Native.Bind {observed=Native.No_native_call; call}));
  check bool "stale write preserves terminal evidence" true (Native.equal_state observed (read store));
  commit store operation (Native.Bind {observed; call});
  commit store operation (Native.Terminal {call_id=next_call_id; disposition={Agent.outcome=Agent.Terminal_succeeded; recovery=Agent.Retire}});
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:5. ~operation_id ~outcome_ref:"verified-owner-receipt" |> ok);
  check bool "Owner receipt transaction retires locator" true (Native.equal_state Native.No_native_call (read store))

let history store =
  match Keeper_chat_execution_record.semantic_get store (Keeper_execution_scope_id.direct_operation operation_id) with
  | Ok (Some execution) -> execution.Keeper_semantic_execution.native_calls
  | Ok None -> []
  | Error error -> fail (Keeper_chat_execution_record.semantic_error_to_string error)

let test_completed_history_keeps_every_call_after_reopen () = with_store @@ fun path store operation ->
  let first = make_call operation in
  bind store operation first;
  commit store operation (Native.Checkpoint {call_id; observed=checkpoint 1; checkpoint=checkpoint 2});
  terminal store operation Agent.Retire;
  let second_seed = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "later-native-trace" |> value)
      ~turn_count:1 ~sha256:(checkpoint 1).sha256
    |> function Ok reference -> reference | Error _ -> fail "second trace fixture" in
  let second = Native.create ~call_id:next_call_id ~runtime_id:"native.secondary"
      ~operation_digest:operation.Operation.execution_digest
      ~api:Native.Continue_from_checkpoint ~seed_checkpoint:second_seed
      ~locator:(locator next_call_id) |> value in
  commit store operation (Native.Bind {observed=read store; call=second});
  commit store operation (Native.Terminal {call_id=next_call_id;
    disposition={Agent.outcome=Agent.Terminal_succeeded; recovery=Agent.Retire}});
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:5. ~operation_id ~outcome_ref:"owner-accepted" |> ok);
  let expected = [Native.history_ref first; Native.history_ref second] in
  with_reopened path store @@ fun reopened ->
  check bool "settlement retains each original call, trace and opaque locator" true
    (List.equal Native.equal_history_ref expected (history reopened));
  check bool "historical references grant no continuation" true
    (Native.equal_state Native.No_native_call (read reopened));
  check bool "completed operation is not dispatched after restart" true
    (Option.is_none (Keeper_chat_operation_queue.claim_next reopened ~now:6. |> ok));
  (match Keeper_chat_operation_inspection.inspect_native_history ~path ~operation_id |> ok with
   | Some history -> check bool "read-only history has the same settled associations" true
       (List.equal Native.equal_history_ref expected history.calls)
   | None -> fail "completed operation store disappeared");
  match Keeper_chat_execution_record.semantic_get reopened (Keeper_execution_scope_id.direct_operation operation_id) with
  | Ok (Some execution) ->
    check int "historical calls do not pin checkpoint payloads" 0
      (List.length (Keeper_semantic_execution.checkpoint_references execution))
  | Ok None | Error _ -> fail "completed execution is unavailable"

let with_native_batch f =
  let directory = Filename.temp_dir "native-batch" "" in
  let path = Filename.concat directory Keeper_chat_operation_store.database_file in
  let store = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result)) (fun () ->
    let member = Operation.Operation_id.of_string "native-batch-member" |> value in
    submit store operation_id "first";
    submit store member "second";
    let batch _ _ = Ok (Some {Keeper_chat_operation_queue.members=[operation_id; member]; input=`Assoc ["text", `String "combined"]}) in
    let operation = match Keeper_chat_operation_queue.claim_next ~batch store ~now:2. |> ok with
      | Some operation -> operation | None -> fail "batch was not claimed" in
    let call = make_call operation in
    bind store operation call;
    f path store operation member call)

let test_batch_history_uses_the_stored_execution_leader () =
  with_native_batch @@ fun path store operation member call ->
  terminal store operation Agent.Retire;
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"batch-accepted" |> ok);
  match Keeper_chat_operation_inspection.inspect_native_history ~path ~operation_id:member |> ok with
  | Some history ->
    check bool "member resolves to the original execution" true
      (Operation.Operation_id.equal operation_id history.execution_operation_id);
    check bool "member gets the leader's call, not an empty sibling history" true
      (List.equal Native.equal_history_ref [Native.history_ref call] history.calls)
  | None -> fail "batch store disappeared"

let test_history_uses_the_native_bind_transaction () = with_store @@ fun _path store operation ->
  let call = make_call operation in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected "uncommitted Bind became successful" (mutate store operation (Native.Bind {observed=Native.No_native_call; call}));
  check int "rolled back call has no historical association" 0 (List.length (history store));
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  bind store operation call;
  commit store operation (Native.Bind {observed=read store; call});
  commit store operation (Native.Checkpoint {call_id; observed=checkpoint 1; checkpoint=checkpoint 2});
  check int "uncertain commit readback and repeated callbacks keep one association" 1 (List.length (history store));
  terminal store operation Agent.Retire;
  let next = make_call ~id:next_call_id operation in
  commit store operation (Native.Bind {observed=read store; call=next});
  commit store operation (Native.Terminal {call_id=next_call_id; disposition=disposition Agent.Retire});
  rejected "retired historical identity became a new call"
    (mutate store operation (Native.Bind {observed=read store; call}));
  check bool "rejected reactivation preserves both historical associations" true
    (List.equal Native.equal_history_ref [Native.history_ref call; Native.history_ref next] (history store))

let semantic_record store id =
  match Keeper_chat_execution_record.semantic_get store id with
  | Ok (Some execution) -> execution
  | Ok None -> fail "native execution disappeared"
  | Error error -> fail (Keeper_chat_execution_record.semantic_error_to_string error)

let with_mixed_native_records f =
  with_store ~before:(fun store ->
    let inventory = Keeper_chat_operation_store.inventory store |> ok in
    check int "a fresh store has no queued operations" 0 inventory.queued_count;
    check int "a fresh store has no settled operations" 0 inventory.terminal_count;
    check bool "a fresh store has no running operation" true
      (Option.is_none inventory.running_operation_id)) @@ fun path store settled ->
  bind store settled (make_call settled);
  terminal store settled Agent.Retire;
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"accepted-before-restart" |> ok);
  let active_id = Operation.Operation_id.of_string "native-active-operation" |> value in
  submit store active_id "active input";
  let active = claim store in
  check bool "the second operation is claimed" true
    (Operation.Operation_id.equal active.operation_id active_id);
  Keeper_chat_native_call.update_direct_native_call store ~now:5. ~operation_id:active_id
    ~execution_digest:active.execution_digest
    (Native.Bind {observed=Native.No_native_call; call=make_call ~id:next_call_id active}) |> ok;
  let settled = semantic_record store (Scope.direct_operation operation_id) in
  let active = semantic_record store (Scope.direct_operation active_id) in
  check bool "the fixture retains a settled execution" true (Semantic.is_terminal settled);
  check bool "the fixture retains an active execution" false (Semantic.is_terminal active);
  Keeper_chat_operation_store.close store |> ok;
  f path settled active

let test_openers_accept_fresh_and_current_native_records () =
  with_mixed_native_records @@ fun path settled active ->
  List.iter (fun (label, opener) ->
    let store = opener ~path |> ok in
    Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> ok) (fun () ->
      List.iter (fun expected ->
        let actual = semantic_record store expected.Semantic.id in
        check bool (label ^ " preserves the exact native record") true
          (Semantic.to_json expected = Semantic.to_json actual)) [settled; active]))
    ["open_or_create", Keeper_chat_operation_store.open_or_create; "open_existing", Keeper_chat_operation_store.open_existing]

let sqlite_fixture path f =
  let db = Sqlite3.db_open path in
  Fun.protect ~finally:(fun () -> check bool "fixture connection closed" true (Sqlite3.db_close db))
    (fun () -> f db)

let fixture_statement db query f =
  let stmt = Sqlite3.prepare db query in
  Fun.protect ~finally:(fun () -> check bool "fixture statement finalized" true
      (Sqlite3.finalize stmt = Sqlite3.Rc.OK)) (fun () -> f stmt)

let test_store_recovery_closes_and_classifies_the_batch_atomically () =
  with_native_batch @@ fun path store _operation member call ->
  Keeper_chat_operation_store.close store |> ok;
  sqlite_fixture path (fun db ->
    Sqlite3.Rc.check (Sqlite3.exec db "ALTER TABLE operations DROP COLUMN failure_issue"));
  let recovered = Keeper_chat_operation_store.open_existing ~path |> ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close recovered |> ok) @@ fun () ->
  let settle () = Keeper_chat_operation_settlement.settle_running_without_executor recovered ~cause:Keeper_chat_operation_settlement.After_store_recovery ~now:4. in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  (match settle () with
   | Error (Keeper_chat_operation_store.Store_unavailable _) -> ()
   | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "rolled-back outage settlement was acknowledged");
  check bool "rollback keeps the active call" true (Native.equal_state (Native.Active call) (read recovered));
  check int "rollback fails no member" 0 (List.length (Keeper_chat_operation_store.list_failed recovered |> ok));
  check int "rollback releases nothing" 0 (List.length (Keeper_chat_operation_store.take_released_checkpoints recovered));
  (match settle () |> ok with
   | [{Operation.state=Operation.Running _; operation_id=id; _}] when Operation.Operation_id.equal id operation_id -> ()
   | _ -> fail "outage settlement lost the original running leader");
  with_reopened path recovered @@ fun reopened ->
  check bool "the closed call and failures survive reopen" true
    (Native.equal_state (Native.Terminal_unacknowledged (call, Native.unknown_effect_disposition)) (read reopened));
  check_failures reopened ~kind:Operation.Store_unavailable
    ~issue:(Some Connector_laws.Check_effect) [operation_id; member]

let scope_key id = Yojson.Safe.to_string (Scope.to_json id)

let rewrite_semantic_fixture path id ~column replacement =
  sqlite_fixture path @@ fun db ->
  let sql query = check bool "fixture SQL succeeds" true (Sqlite3.exec db query = Sqlite3.Rc.OK) in
  sql "BEGIN IMMEDIATE";
  let trigger = fixture_statement db
      "SELECT sql FROM sqlite_master WHERE name='semantic_terminal_update_immutable'" (fun stmt ->
        check bool "terminal trigger exists" true (Sqlite3.step stmt = Sqlite3.Rc.ROW);
        let trigger = Sqlite3.column_text stmt 0 in
        check bool "terminal trigger is unique" true (Sqlite3.step stmt = Sqlite3.Rc.DONE);
        trigger) in
  (* Alter saved fixture bytes, then restore the exact schema before opening.
     The refusal must concern the record, not an absent immutability trigger. *)
  sql "DROP TRIGGER semantic_terminal_update_immutable";
  fixture_statement db ("UPDATE semantic_executions SET " ^ column ^ "=? WHERE scope_key=?")
    (fun stmt ->
      check bool "replacement bound" true (Sqlite3.bind stmt 1 replacement = Sqlite3.Rc.OK);
      check bool "scope bound" true (Sqlite3.bind_text stmt 2 (scope_key id) = Sqlite3.Rc.OK);
      check bool "saved record changed" true (Sqlite3.step stmt = Sqlite3.Rc.DONE);
      check int "exactly one record changed" 1 (Sqlite3.changes db));
  sql trigger;
  sql "COMMIT"

let saved_files path =
  let directory = Filename.dirname path in
  Sys.readdir directory |> Array.to_list |> List.sort String.compare
  |> List.map (fun name -> name,
      In_channel.with_open_bin (Filename.concat directory name) In_channel.input_all)

let assert_saved_state_refused path id detail =
  let before = saved_files path in
  let open_candidate opener () =
    match opener ~path with
    | Error error -> Error error
    | Ok store -> Keeper_chat_operation_store.close store |> ok; Ok () in
  List.iter (fun (label, inspect) ->
    (match inspect () with
     | Error (Keeper_chat_operation_store.Integrity_error actual) ->
       check string (label ^ " identifies the saved scope and decoder failure")
         ("semantic execution " ^ scope_key id ^ ": " ^ detail) actual
     | Error ((Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _
              | Keeper_chat_operation_store.Not_running _ | Keeper_chat_operation_store.Idempotency_conflict _
              | Keeper_chat_operation_store.Store_unavailable _ | Keeper_chat_operation_store.Native_call_unsettled) as error) ->
       fail (label ^ ": " ^ Keeper_chat_operation_store.error_to_string error)
     | Ok () -> fail (label ^ " admitted unsupported saved state"));
    check bool (label ^ " preserves the database and SQLite sidecar bytes") true
      (before = saved_files path))
    [ "open_or_create", open_candidate Keeper_chat_operation_store.open_or_create
    ; "open_existing", open_candidate Keeper_chat_operation_store.open_existing
    ; "inspect_outstanding", (fun () -> Keeper_chat_operation_inspection.inspect_outstanding ~path |> Result.map (fun _ -> ()))
    ; "inspect_durable_records", (fun () -> Keeper_chat_operation_inspection.inspect_durable_records ~path |> Result.map (fun _ -> ())) ]

let test_openers_refuse_mixed_unsupported_records () =
  List.iter (fun corrupt_settled ->
    with_mixed_native_records @@ fun path settled active ->
    let execution = if corrupt_settled then settled else active in
    let fields = Semantic.to_json execution |> Yojson.Safe.Util.to_assoc in
    let json = `Assoc (("schema", `String "masc.keeper_semantic_execution.v1")
      :: List.remove_assoc "native_calls" (List.remove_assoc "schema" fields)) in
    let detail = match Semantic.of_json json with
      | Error error -> Semantic.error_to_string error
      | Ok _ -> fail "unsupported saved-record fixture is readable" in
    rewrite_semantic_fixture path execution.id ~column:"record_json"
      (Sqlite3.Data.TEXT (Operation.canonical_json_string json |> value));
    assert_saved_state_refused path execution.id detail) [false; true]

let test_openers_refuse_semantic_index_mismatch () =
  with_mixed_native_records @@ fun path settled _active ->
  rewrite_semantic_fixture path settled.id ~column:"revision"
    (Sqlite3.Data.INT (Int64.succ settled.revision));
  assert_saved_state_refused path settled.id "index and record disagree"

let test_stale_checkpoint_digest_and_commit_readback () = with_store @@ fun _path store operation ->
  let call = make_call operation in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  bind store operation call;
  commit store operation (Native.Checkpoint {call_id; observed=checkpoint 1; checkpoint=checkpoint 2});
  rejected "stale checkpoint accepted" (mutate store operation (Native.Checkpoint {call_id; observed=checkpoint 1; checkpoint=checkpoint 3}));
  rejected "wrong operation digest accepted"
    (Keeper_chat_native_call.update_direct_native_call store ~now:4. ~operation_id ~execution_digest:(String.make 64 'a')
       (Native.Terminal {call_id; disposition=disposition Agent.Retire}));
  (match Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"missing-core-receipt" with
   | Error Keeper_chat_operation_store.Native_call_unsettled -> ()
   | Ok _ | Error _ -> fail "active scope completed without terminal receipt");
  match read store with
  | Native.Active current -> check bool "failed writes preserve latest checkpoint" true (Keeper_checkpoint_ref.equal current.checkpoint (checkpoint 2))
  | _ -> fail "failed writes changed native call state"

let test_checkpoint_deferral_acknowledges_only_committed_retirement () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  terminal store operation Agent.Retire;
  let before = read store in
  let defer () = Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:4. ~operation_id
    ~execution_digest:operation.Operation.execution_digest
    ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 1)) in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected "failed deferral was acknowledged" (defer ());
  check bool "failed deferral retains native terminal" true (Native.equal_state before (read store));
  ignore (defer () |> ok);
  check bool "committed checkpoint owns continuation" true (Native.equal_state Native.No_native_call (read store));
  check bool "same operation is queued" true
    (match Keeper_chat_operation_store.get store operation_id |> ok with Some {Operation.state=Operation.Queued; _} -> true | _ -> false)

let still_running store =
  match Keeper_chat_operation_store.get store operation_id |> ok with
  | Some {Operation.state=Operation.Running _; _} -> true
  | Some _ | None -> false

let settle_failed store ~now =
  Keeper_chat_operation_settlement.fail_running store ~now ~operation_id ~kind:Operation.Turn_cancelled
    ~detail:"operator interrupted the turn" ~outcome_ref:None

let test_settling_an_active_call_is_a_precondition_not_corruption () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  let before = read store in
  (match settle_failed store ~now:4. with
   | Error Keeper_chat_operation_store.Native_call_unsettled -> ()
   | Ok _ | Error _ -> fail "failing an active call was not refused as unsettled");
  (match Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"x" with
   | Error Keeper_chat_operation_store.Native_call_unsettled -> ()
   | Ok _ | Error _ -> fail "completing an active call was not refused as unsettled");
  (match Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:4. ~operation_id
           ~execution_digest:operation.Operation.execution_digest
           ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 1)) with
   | Error Keeper_chat_operation_store.Native_call_unsettled -> ()
   | Ok _ | Error _ -> fail "suspending an active call was not refused as unsettled");
  check bool "refusals keep the operation running" true (still_running store);
  check bool "refusals keep the active call" true (Native.equal_state before (read store));
  terminal store operation Agent.Retire;
  (match settle_failed store ~now:5. with
   | Ok {Operation.state=Operation.Failed {failure={issue=None; _}; _}; _} -> ()
   | Ok _ | Error _ -> fail "retirement did not allow an unclassified failure")

let test_unknown_effect_receipt_lets_the_operation_fail_but_not_complete () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  terminal store operation (Agent.Operator_repair_required Agent.Effect_outcome_unknown);
  (match Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"x" with
   | Error Keeper_chat_operation_store.Native_call_unsettled -> ()
   | Ok _ | Error _ -> fail "an unknown effect completed, or its refusal was not a precondition");
  (match Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:4. ~operation_id
           ~execution_digest:operation.Operation.execution_digest
           ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 1)) with
   | Error Keeper_chat_operation_store.Native_call_unsettled -> ()
   | Ok _ | Error _ -> fail "an unknown effect resumed through another continuation");
  (match settle_failed store ~now:5. with
   | Ok {Operation.state=Operation.Failed {failure={issue=Some Connector_laws.Check_effect; _}; _}; _} -> ()
   | Ok _ | Error _ -> fail "the failure did not report the unknown effect");
  (match read store with
   | Native.Terminal_unacknowledged (_, {Agent.recovery=Agent.Operator_repair_required Agent.Effect_outcome_unknown; _}) -> ()
   | Native.No_native_call | Native.Goes_on _ | Native.Active _ | Native.Terminal_unacknowledged _ ->
     fail "the unknown-effect receipt was not preserved")

let shas = List.map (fun (reference : Keeper_checkpoint_ref.t) -> reference.sha256)
let released label expected store =
  check (list string) label (shas expected)
    (Keeper_chat_operation_store.take_released_checkpoints store |> List.map Keeper_chat_operation_store.released_reference |> shas)
let advance store operation ~observed ~next =
  commit store operation (Native.Checkpoint {call_id; observed=checkpoint observed; checkpoint=checkpoint next})
let retired_after_advancing store operation =
  bind store operation (make_call operation);
  advance store operation ~observed:1 ~next:2;
  terminal store operation Agent.Retire;
  released "the call so far released nothing" [] store

let test_a_native_commit_releases_what_it_stopped_naming () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  released "a first bind releases nothing" [] store;
  advance store operation ~observed:1 ~next:2;
  released "advancing off the seed keeps the seed" [] store;
  advance store operation ~observed:2 ~next:3;
  released "the superseded checkpoint is released" [checkpoint 2] store;
  released "a release is handed over once" [] store;
  advance store operation ~observed:3 ~next:3;
  released "committing the current checkpoint again releases nothing" [] store;
  terminal store operation Agent.Retire;
  released "a terminal receipt keeps both references" [] store;
  commit store operation (Native.Bind {observed=read store; call=make_call ~id:next_call_id ~seed:4 operation});
  released "the next call releases the retired call's seed and latest checkpoint"
    [checkpoint 1; checkpoint 3] store

let test_a_replacement_seeded_from_the_retired_checkpoint_keeps_it () = with_store @@ fun _path store operation ->
  retired_after_advancing store operation;
  commit store operation (Native.Bind {observed=read store; call=make_call ~id:next_call_id ~seed:2 operation});
  released "only the retired seed is released" [checkpoint 1] store

let test_settlement_releases_the_retired_call () = with_store @@ fun _path store operation ->
  retired_after_advancing store operation;
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"owner-receipt" |> ok);
  released "acknowledging the receipt releases its seed and latest checkpoint"
    [checkpoint 1; checkpoint 2] store

let test_failure_settlement_releases_the_retired_call () = with_store @@ fun _path store operation ->
  retired_after_advancing store operation;
  ignore (settle_failed store ~now:4. |> ok);
  released "a failed operation releases its retired call" [checkpoint 1; checkpoint 2] store

(* A cooperative yield commits the canonical checkpoint and retires the native
   call in one transaction. Here the canonical checkpoint has the bytes of the
   call's latest one, so that file is still read and only the seed goes. *)
let test_a_suspend_keeps_the_checkpoint_it_names () = with_store @@ fun _path store operation ->
  retired_after_advancing store operation;
  ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:4. ~operation_id
            ~execution_digest:operation.Operation.execution_digest
            ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 2)) |> ok);
  released "only the seed is released" [checkpoint 1] store;
  let resumed = claim store in
  check bool "the deferred operation resumes" true
    (Operation.Operation_id.equal resumed.operation_id operation_id);
  Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:5. ~operation_id
    ~observed:(Keeper_semantic_execution.Agent_core (checkpoint 2)) |> ok;
  released "resuming releases the checkpoint the suspension named" [checkpoint 2] store

(* Another operation of the same keeper waits on a Gate with a checkpoint whose
   bytes, and so sha256, equal one the native call supersedes. That file is
   still read by the waiting operation and must not be released. *)
let gate_waiting_on reference store =
  let gate_operation_id = Operation.Operation_id.of_string "native-gate-operation" |> value in
  submit store gate_operation_id "approve first";
  let gate_operation = claim store in
  let obligation = Keeper_semantic_execution.gate_obligation ~approval_id:"approval"
      ~tool_name:"tool_execute" ~input_hash:(Agent_core_sha256.hex "tool input")
    |> value in
  let waiting = Keeper_semantic_execution.gate_wait ~checkpoint:reference ~obligations:[obligation]
    |> value in
  ignore (Keeper_chat_gate_wait.defer_direct_gate store ~now:1.5 ~operation_id:gate_operation_id
            ~execution_digest:gate_operation.Operation.execution_digest ~waiting |> ok);
  ignore (Keeper_chat_operation_store.take_released_checkpoints store : Keeper_chat_operation_store.released_checkpoint list)

let test_a_reference_another_execution_names_is_kept () =
  with_store ~before:(gate_waiting_on (checkpoint 2)) @@ fun _path store operation ->
  bind store operation (make_call operation);
  advance store operation ~observed:1 ~next:2;
  advance store operation ~observed:2 ~next:3;
  released "a checkpoint the Gate wait names is kept" [] store;
  advance store operation ~observed:3 ~next:4;
  released "the next superseded checkpoint is released" [checkpoint 3] store

let test_only_a_committed_transaction_releases () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  advance store operation ~observed:1 ~next:2;
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected "an uncommitted advance was reported"
    (mutate store operation (Native.Checkpoint {call_id; observed=checkpoint 2; checkpoint=checkpoint 3}));
  released "a rolled-back transaction releases nothing" [] store;
  (match read store with
   | Native.Active call ->
     check bool "the rolled-back advance still names its source" true
       (Keeper_checkpoint_ref.equal call.checkpoint (checkpoint 2))
   | Native.No_native_call | Native.Goes_on _ | Native.Terminal_unacknowledged _ -> fail "failed commit changed the call");
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  advance store operation ~observed:2 ~next:3;
  released "an uncertain commit releases nothing, even once readback confirms it" [] store;
  advance store operation ~observed:3 ~next:4;
  released "the next commit releases only what it stopped naming" [checkpoint 3] store

(* A restart settles a call that had no Owner receipt and keeps the receipt.
   The settled execution never resumes, so the receipt keeps the call's
   identity and the settlement releases both of its checkpoints. *)
let test_a_restart_settlement_releases_the_receipt_checkpoints () =
  with_store @@ fun path store operation ->
  retired_after_advancing store operation;
  let receipt = read store in
  ignore (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok : Operation.t list);
  released "the restart releases the receipt's seed and latest checkpoint"
    [checkpoint 1; checkpoint 2] store;
  check bool "the settled execution keeps the receipt" true (Native.equal_state receipt (read store));
  with_reopened path store @@ fun reopened ->
  check bool "the receipt survives a reopen" true (Native.equal_state receipt (read reopened))

(* An unknown effect lets the operation fail and keeps its receipt. The failed
   execution never resumes either, so its checkpoints are released. *)
let test_an_unknown_effect_failure_releases_its_checkpoints () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  advance store operation ~observed:1 ~next:2;
  terminal store operation (Agent.Operator_repair_required Agent.Effect_outcome_unknown);
  let receipt = read store in
  released "the unknown-effect call so far released nothing" [] store;
  ignore (settle_failed store ~now:4. |> ok);
  released "the failure releases the receipt's seed and latest checkpoint"
    [checkpoint 1; checkpoint 2] store;
  check bool "the failed execution keeps the unknown-effect receipt" true
    (Native.equal_state receipt (read store))

(* A restart requeues an operation with its call still Active. No executor
   holds that call, so the operator's cancel closes it. *)
let test_cancel_closes_the_active_call_of_a_requeued_operation () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  advance store operation ~observed:1 ~next:2;
  check int "a restart without a journal terminal interrupts nothing" 0
    (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok));
  released "the requeue released nothing" [] store;
  (match Keeper_chat_operation_settlement.cancel_queued store ~now:5. ~operation_id |> ok with
   | {Operation.state=Operation.Cancelled _; _} -> ()
   | {Operation.state=(Operation.Queued | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _); _} ->
     fail "the requeued operation was not cancelled");
  let receipt = read store in
  (match receipt with
   | Native.Terminal_unacknowledged (closed, disposition) ->
     check string "the receipt names the cut-off call" call_id closed.call_id;
     check bool "the call is closed as an unknown effect" true
       (disposition = Native.unknown_effect_disposition)
   | Native.No_native_call | Native.Active _ | Native.Goes_on _ -> fail "the cancel left the call open or dropped its receipt");
  released "the cancel releases the call's seed and latest checkpoint" [checkpoint 1; checkpoint 2] store;
  check bool "the cancelled operation is never claimed" true
    (Option.is_none (Keeper_chat_operation_queue.claim_next store ~now:6. |> ok));
  with_reopened path store @@ fun reopened ->
  check bool "the receipt survives a reopen" true (Native.equal_state receipt (read reopened))

(* "Do X" is running when a restart cuts its call. An interactive "cancel that"
   that comes in after the restart runs after it. *)
let test_a_requeued_call_keeps_its_place () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  with_reopened path store @@ fun reopened ->
  ignore (Keeper_chat_operation_settlement.settle_running_without_executor
    ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok : Operation.t list);
  let input = `Assoc ["text", `String "cancel that"] in
  let alone (incoming : Operation.t) _ =
    Ok (Some {Keeper_chat_operation_queue.members=[incoming.operation_id]; input}) in
  ignore (Keeper_chat_operation_queue.submit ~priority:alone reopened ~now:5.
    ~operation_id:(Operation.Operation_id.of_string "cancel-that" |> value)
    ~source:(`Assoc ["kind", `String "fixture"]) ~input |> ok);
  check string "the cut request is claimed first" (Operation.Operation_id.to_string operation_id)
    (Operation.Operation_id.to_string (claim reopened).operation_id)

(* The states of a request whose old call is over and whose new call is not open
   yet. A process can end in each of them. *)
let between_calls =
  [ "the store says that it goes on", (fun store operation ->
      commit store operation (Native.Go_on {call_id}))
  ; "its last candidate failed", (fun store operation ->
      commit store operation (Native.Terminal {call_id; disposition=refused_by_the_model})) ]

let each_between_calls test =
  List.iter (fun (label, leave) -> with_store (fun path store operation ->
    bind store operation (make_call operation);
    advance store operation ~observed:1 ~next:2;
    leave store operation;
    with_reopened path store (test label operation))) between_calls

let restart store =
  Keeper_chat_operation_settlement.settle_running_without_executor
    ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok

let test_a_restart_goes_on_between_two_calls () = each_between_calls @@ fun label operation store ->
  check int (label ^ ": nothing is interrupted") 0 (List.length (restart store));
  released (label ^ ": the restart releases nothing") [] store;
  let claimed = claim store in
  check bool (label ^ ": the same request is claimed") true
    (Operation.Operation_id.equal claimed.operation_id operation.Operation.operation_id
     && claimed.input = operation.input);
  let going_on = read store in
  (match going_on with
   | Native.Goes_on call ->
     check bool (label ^ ": from the last checkpoint") true
       (Keeper_checkpoint_ref.equal call.checkpoint (checkpoint 2))
   | Native.No_native_call | Native.Active _ | Native.Terminal_unacknowledged _ ->
     fail (label ^ ": it lost what it goes on from"));
  mutate store claimed (Native.Bind {observed=going_on; call=make_call operation})
  |> rejected (label ^ ": the ended call was opened again");
  commit store claimed (Native.Bind {observed=going_on; call=make_call ~id:next_call_id ~seed:2 operation});
  check bool (label ^ ": a new call is open") true
    (match read store with
     | Native.Active call -> String.equal call.call_id next_call_id
     | Native.No_native_call | Native.Goes_on _ | Native.Terminal_unacknowledged _ -> false)

let test_a_failed_journal_goes_on_after_a_restart () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  with_reopened path store @@ fun reopened ->
  let settled = Keeper_chat_operation_settlement.settle_running_without_executor_with_journal_terminal
    ~observations:(List.map (fun observed -> observed, Ok (Some refused_by_the_model))
      (Keeper_chat_operation_settlement.running_native_calls reopened |> ok))
    ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok in
  check int "nobody was told of the failure, so it is no interruption" 0 (List.length settled);
  check bool "the operation goes on from the failed call" true
    (match read reopened with
     | Native.Goes_on call -> String.equal call.call_id call_id
     | Native.No_native_call | Native.Active _ | Native.Terminal_unacknowledged _ -> false)

let test_a_cancel_between_two_calls_ends_the_request () = each_between_calls @@ fun label _operation store ->
  check int (label ^ ": nothing is interrupted") 0 (List.length (restart store));
  ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:5. ~operation_id |> ok : Operation.t);
  check bool (label ^ ": no call is kept") true (Native.equal_state Native.No_native_call (read store));
  released (label ^ ": both checkpoints are released") [checkpoint 1; checkpoint 2] store;
  check bool (label ^ ": it is never claimed") true
    (Option.is_none (Keeper_chat_operation_queue.claim_next store ~now:6. |> ok))

let test_a_call_called_off_is_not_gone_on_from () =
  List.iter (fun recovery -> with_store (fun _path store operation ->
    bind store operation (make_call operation);
    terminal store operation recovery;
    mutate store operation (Native.Go_on {call_id}) |> rejected "a call that was called off goes on"))
    [Agent.Retire; Agent.Operator_repair_required Agent.Effect_outcome_unknown]

(* Only the client records what it does, so nothing may run the request again
   once it was let in. *)
let test_an_official_client_ends_what_a_restart_goes_on_from () =
  each_between_calls @@ fun label operation store ->
  ignore (restart store : Operation.t list);
  let claimed = claim store in
  Keeper_chat_preparation_wait.enter_direct_preparation store ~now:5. ~operation_id
    ~execution_digest:operation.Operation.execution_digest |> ok;
  check bool (label ^ ": the call is let go of") true
    (Native.equal_state Native.No_native_call (read store));
  check int (label ^ ": the next restart interrupts it") 1 (List.length (restart store));
  check bool (label ^ ": it is not run again") true
    (Option.is_none (Keeper_chat_operation_queue.claim_next store ~now:6. |> ok));
  check bool (label ^ ": the same request") true (Operation.Operation_id.equal claimed.operation_id operation_id)

(* The release reads only the rows SQL lets through. On a store holding every
   kind of row, that selection is exactly what the startup sweep's inspection
   keeps after decoding everything. *)
let test_the_release_selection_matches_the_sweep () =
  let directory = Filename.temp_dir "native-call-owner" "" in
  let path = Filename.concat directory Keeper_chat_operation_store.For_testing.database_file in
  let store = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result)) (fun () ->
    let id name = Operation.Operation_id.of_string name |> value in
    gate_waiting_on (checkpoint 9) store;
    let cancelled = id "native-cancelled-operation" in
    submit store cancelled "cancel me";
    let operation = claim store in
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:2. ~operation_id:cancelled
              ~execution_digest:operation.Operation.execution_digest
              ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 8)) |> ok);
    ignore (Keeper_chat_operation_settlement.cancel_queued store ~now:2.5 ~operation_id:cancelled |> ok);
    let completed = id "native-completed-operation" in
    submit store completed "complete me";
    let operation = claim store in
    let call = Native.create ~call_id ~runtime_id:"native.primary"
        ~operation_digest:operation.Operation.execution_digest
        ~api:(Native.New_input {seed_message_count=3}) ~seed_checkpoint:(checkpoint 1)
        ~locator:(locator call_id) |> value in
    let commit_to operation_id change = Keeper_chat_native_call.update_direct_native_call store ~now:3. ~operation_id
        ~execution_digest:operation.Operation.execution_digest change |> ok in
    commit_to completed (Native.Bind {observed=Native.No_native_call; call});
    commit_to completed (Native.Terminal {call_id; disposition=disposition Agent.Retire});
    ignore (Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id:completed ~outcome_ref:"done" |> ok);
    let interrupted = id "native-interrupted-operation" in
    submit store interrupted "interrupt me";
    let operation = claim store in
    let call = Native.create ~call_id:next_call_id ~runtime_id:"native.primary"
        ~operation_digest:operation.Operation.execution_digest
        ~api:(Native.New_input {seed_message_count=3}) ~seed_checkpoint:(checkpoint 3)
        ~locator:(locator next_call_id) |> value in
    let commit change = Keeper_chat_native_call.update_direct_native_call store ~now:5. ~operation_id:interrupted
        ~execution_digest:operation.Operation.execution_digest change |> ok in
    commit (Native.Bind {observed=Native.No_native_call; call});
    commit (Native.Terminal {call_id=next_call_id; disposition=disposition Agent.Retire});
    ignore (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:6. |> ok : Operation.t list);
    let suspended = id "native-suspended-operation" in
    submit store suspended "suspend me";
    let operation = claim store in
    ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:7. ~operation_id:suspended
              ~execution_digest:operation.Operation.execution_digest
              ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 4)) |> ok);
    let ids executions =
      List.map (fun (execution : Keeper_semantic_execution.t) ->
          Yojson.Safe.to_string (Keeper_execution_scope_id.to_json execution.id)) executions
      |> List.sort String.compare in
    let selected = Keeper_chat_operation_store.For_testing.owning_semantic_executions store |> ok in
    let swept = match Keeper_chat_operation_inspection.inspect_outstanding ~path |> ok with
      | Keeper_chat_operation_inspection.Stored_operations {semantic_executions; _} -> semantic_executions
      | Keeper_chat_operation_inspection.Missing_store -> fail "the store is missing" in
    let all = match Keeper_chat_operation_inspection.inspect_durable_records ~path |> ok with
      | Keeper_chat_operation_inspection.Stored_durable_records {semantic_executions; _} -> semantic_executions
      | Keeper_chat_operation_inspection.Missing_durable_store -> fail "the store is missing" in
    check int "every kind of row is present" 5 (List.length all);
    check (list string) "the release selects what the sweep keeps" (ids swept) (ids selected);
    check int "the gate wait and the suspension" 2
      (List.length selected))

let input_updated = function
  | Keeper_chat_input_checkpoint.Input_checkpoint_updated -> ()
  | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed _ -> fail "input checkpoint source unexpectedly changed"
let current_input store = match Keeper_chat_input_checkpoint.input_checkpoint store
  ~trace_id:(Keeper_id.Trace_id.of_string "native-trace" |> value) |> ok with
  | Keeper_chat_operation_store.Input_observed reference -> Some reference
  | Input_unobserved -> None
  | Prior_input_unavailable -> fail "unexpected unavailable input history"
let check_input label expected store =
  check bool label true (Option.equal Keeper_checkpoint_ref.equal expected (current_input store))
let advance_input store operation ~observed ~observed_input checkpoint =
  Keeper_chat_native_call.update_direct_input_checkpoint store ~now:4. ~operation_id
    ~execution_digest:operation.Operation.execution_digest ~call_id ~observed ~observed_input ~checkpoint

let test_input_owner_survives_retirement_and_reopen () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  advance_input store operation ~observed:(checkpoint 1) ~observed_input:None (checkpoint 2)
    |> ok |> input_updated;
  terminal store operation Agent.Retire;
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:5. ~operation_id ~outcome_ref:"input-pause-receipt" |> ok);
  let terminal_row = Keeper_chat_operation_store.get store operation_id |> ok in
  check_input "input owner remains after native retirement" (Some (checkpoint 2)) store;
  check bool "native call is retired" true (Native.equal_state Native.No_native_call (read store));
  (match Keeper_chat_operation_inspection.inspect_outstanding ~path |> ok with
   | Keeper_chat_operation_inspection.Stored_operations {input_checkpoints=[reference]; input_history=Fresh_input_history; semantic_executions=[]; chat_operations=[]} ->
     check bool "settled input still keeps its exact checkpoint live" true
       (Keeper_checkpoint_ref.equal reference (checkpoint 2))
   | Keeper_chat_operation_inspection.Stored_operations _ | Missing_store -> fail "input lifetime was coupled to operation settlement");
  with_reopened path store @@ fun reopened ->
  check_input "input ownership survives restart" (Some (checkpoint 2)) reopened;
  Keeper_chat_input_checkpoint.update_input_checkpoint reopened ~observed:(Some (checkpoint 2)) ~checkpoint:(checkpoint 3)
    |> ok |> input_updated;
  check_input "consumption can advance after terminal operation" (Some (checkpoint 3)) reopened;
  check bool "input update never changes immutable terminal result" true
    (terminal_row = (Keeper_chat_operation_store.get reopened operation_id |> ok));
  match Keeper_chat_input_checkpoint.update_input_checkpoint reopened ~observed:(Some (checkpoint 2)) ~checkpoint:(checkpoint 4) |> ok with
  | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed (Keeper_chat_operation_store.Input_observed current) ->
    check bool "stale input cannot resurrect after a new observation" true
      (Keeper_checkpoint_ref.equal current (checkpoint 3))
  | Input_checkpoint_updated | Input_checkpoint_source_changed (Input_unobserved | Prior_input_unavailable) -> fail "stale input was admitted"

let test_input_and_native_checkpoint_commit_atomically () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  let advance () = advance_input store operation ~observed:(checkpoint 1) ~observed_input:None (checkpoint 2) in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected "precommit failure was hidden" (advance ());
  check_input "failed commit installs no input owner" None store;
  (match read store with Native.Active call ->
    check bool "failed commit does not advance native checkpoint" true
      (Keeper_checkpoint_ref.equal call.checkpoint (checkpoint 1))
   | No_native_call | Goes_on _ | Terminal_unacknowledged _ -> fail "native authority was lost");
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  (match advance () with
   | Error (Keeper_chat_operation_store.Store_unavailable _) -> ()
   | Ok _ | Error _ -> fail "uncertain input commit was not retained as a storage error");
  check_input "uncertain commit can have installed actual input owner" (Some (checkpoint 2)) store;
  (match read store with Native.Active call ->
    check bool "native ref and input owner advance together" true
      (Keeper_checkpoint_ref.equal call.checkpoint (checkpoint 2))
   | No_native_call | Goes_on _ | Terminal_unacknowledged _ -> fail "native authority was lost");
  check int "uncertain transaction releases no files" 0 (List.length (Keeper_chat_operation_store.take_released_checkpoints store));
  (match advance_input store operation ~observed:(checkpoint 2) ~observed_input:None (checkpoint 3) |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed (Keeper_chat_operation_store.Input_observed actual) ->
     check bool "stale producer gets actual input owner" true (Keeper_checkpoint_ref.equal actual (checkpoint 2))
   | Input_checkpoint_updated | Input_checkpoint_source_changed (Input_unobserved | Prior_input_unavailable) -> fail "stale input source was accepted");
  check_input "stale producer leaves input ref unchanged" (Some (checkpoint 2)) store;
  (match read store with Native.Active call ->
    check bool "stale input predecessor leaves native ref unchanged" true
      (Keeper_checkpoint_ref.equal call.checkpoint (checkpoint 2))
   | No_native_call | Goes_on _ | Terminal_unacknowledged _ -> fail "native authority was lost")

let test_input_retention_shares_native_liveness () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
  commit store operation (Native.Checkpoint {call_id;observed=checkpoint 1;checkpoint=checkpoint 2});
  terminal store operation Agent.Retire;
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:5. ~operation_id ~outcome_ref:"settled" |> ok);
  let released = Keeper_chat_operation_store.take_released_checkpoints store
    |> List.map Keeper_chat_operation_store.released_reference in
  check bool "terminal native checkpoint is released" true
    (List.exists (Keeper_checkpoint_ref.equal (checkpoint 2)) released);
  check bool "input owner protects a retired native seed" false
    (List.exists (Keeper_checkpoint_ref.equal (checkpoint 1)) released);
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:(Some (checkpoint 1)) ~checkpoint:(checkpoint 3)
    |> ok |> input_updated;
  let released = Keeper_chat_operation_store.take_released_checkpoints store |> List.map Keeper_chat_operation_store.released_reference in
  check bool "superseded input ref releases after confirmed commit" true
    (List.exists (Keeper_checkpoint_ref.equal (checkpoint 1)) released)

let test_input_writes_on_closed_store_are_typed () = with_store @@ fun _path store operation ->
  bind store operation (make_call operation);
  ignore (Keeper_chat_operation_store.close store |> ok);
  let closed label = function
    | Error (Keeper_chat_operation_store.Store_unavailable detail) ->
      check string label "database handle is closed" detail
    | Ok _ | Error _ -> fail (label ^ ": closed handle was not refused") in
  closed "native update" (Keeper_chat_native_call.update_direct_native_call store ~now:4. ~operation_id
    ~execution_digest:operation.Operation.execution_digest
    (Native.Checkpoint {call_id;observed=checkpoint 1;checkpoint=checkpoint 2}));
  closed "autonomous input update"
    (Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 2));
  closed "atomic direct input update"
    (advance_input store operation ~observed:(checkpoint 1) ~observed_input:None (checkpoint 2))

let test_input_identity_is_not_an_ordinal () = with_store @@ fun _path store _operation ->
  let first = checkpoint_of_bytes ~turn_count:4 40 in
  let same_turn = checkpoint_of_bytes ~turn_count:4 41 in
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:first |> ok |> input_updated;
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:(Some first) ~checkpoint:same_turn |> ok |> input_updated;
  (match Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:(Some first) ~checkpoint:(checkpoint 5) |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed (Keeper_chat_operation_store.Input_observed actual) ->
     check bool "same turn replacement is detected by exact bytes" true
       (Keeper_checkpoint_ref.equal actual same_turn)
   | Input_checkpoint_updated | Input_checkpoint_source_changed (Input_unobserved | Prior_input_unavailable) -> fail "ordinal was substituted for identity");
  let foreign = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "other-input-trace" |> value)
    ~turn_count:4 ~sha256:(Agent_core_sha256.hex "foreign input")
    |> function Ok reference -> reference | Error _ -> fail "foreign trace fixture" in
  rejected "a previous trace authorized a new trace"
    (Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:(Some same_turn) ~checkpoint:foreign);
  check bool "cross-trace refusal creates no foreign input owner" true
    ((Keeper_chat_input_checkpoint.input_checkpoint store ~trace_id:foreign.trace_id |> ok) = Keeper_chat_operation_store.Input_unobserved);
  rejected "input owner moved behind its source turn"
    (Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:(Some same_turn) ~checkpoint:(checkpoint 3));
  check_input "identity refusals preserve actual current owner" (Some same_turn) store

let test_prior_history_never_becomes_unobserved_or_releasable () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  Keeper_chat_operation_store.close store |> ok;
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  check bool "mark unresolved prior history" true
    (Sqlite3.exec db "UPDATE input_history SET basis='prior_unavailable' WHERE singleton=1" = Sqlite3.Rc.OK);
  check bool "close fixture database" true (Sqlite3.db_close db);
  let reopened = Keeper_chat_operation_store.open_existing ~path |> ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close reopened |> ok) @@ fun () ->
  let trace_id = Keeper_id.Trace_id.of_string "omitted-historical-trace" |> value in
  check bool "an omitted prior trace is unknown, never fresh" true
    ((Keeper_chat_input_checkpoint.input_checkpoint reopened ~trace_id |> ok) = Keeper_chat_operation_store.Prior_input_unavailable);
  (match Keeper_chat_input_checkpoint.update_input_checkpoint reopened ~observed:None ~checkpoint:(checkpoint 2) |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed Keeper_chat_operation_store.Prior_input_unavailable -> ()
   | Input_checkpoint_updated | Input_checkpoint_source_changed (Input_unobserved | Input_observed _) ->
     fail "ordinary input writer fabricated prior authority");
  (match advance_input reopened operation ~observed:(checkpoint 1) ~observed_input:None (checkpoint 2) |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed Keeper_chat_operation_store.Prior_input_unavailable -> ()
   | Input_checkpoint_updated | Input_checkpoint_source_changed (Input_unobserved | Input_observed _) ->
     fail "native input writer fabricated prior authority");
  commit reopened operation (Native.Checkpoint {call_id;observed=checkpoint 1;checkpoint=checkpoint 2});
  check int "unknown prior history prevents confirmed-commit file release" 0
    (List.length (Keeper_chat_operation_store.take_released_checkpoints reopened));
  match Keeper_chat_operation_inspection.inspect_outstanding ~path |> ok with
  | Keeper_chat_operation_inspection.Stored_operations {input_history=Keeper_chat_operation_store.Prior_input_history_unavailable;input_checkpoints=[];_} -> ()
  | Stored_operations _ | Missing_store -> fail "inspection hid the unknown history floor"

let test_retired_cut_bind_and_input_owner_are_atomic () = with_store @@ fun path store operation ->
  bind store operation (make_call operation);
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
  terminal store operation Agent.Retire;
  let observed=read store in
  let cut=checkpoint_of_bytes ~turn_count:1 101 in
  let call=make_call ~id:next_call_id ~seed:2 operation in
  let apply observed_input=Keeper_chat_native_call.bind_direct_input_checkpoint store ~now:5. ~operation_id
      ~execution_digest:operation.Operation.execution_digest ~observed ~call
      ~observed_input ~checkpoint:cut in
  (match apply None |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed _ -> ()
   | Input_checkpoint_updated -> fail "stale input predecessor admitted a new native call");
  check bool "stale input keeps retired native authority" true (Native.equal_state observed (read store));
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected "precommit failure was hidden" (apply (Some (checkpoint 1)));
  check_input "precommit failure keeps old input" (Some (checkpoint 1)) store;
  check bool "precommit failure keeps retired call" true (Native.equal_state observed (read store));
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  rejected "uncertain bind became success" (apply (Some (checkpoint 1)));
  check_input "uncertain commit installed cut input together" (Some cut) store;
  check bool "uncertain commit installed matching next call" true (Native.equal_state (Native.Active call) (read store));
  check int "uncertain bind releases no checkpoints" 0 (List.length (Keeper_chat_operation_store.take_released_checkpoints store));
  (match apply (Some (checkpoint 1)) |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed _ -> ()
   | Input_checkpoint_updated -> fail "old input witness replayed an uncertain bind");
  with_reopened path store @@ fun reopened ->
  check_input "cut ownership survives reopen" (Some cut) reopened;
  check bool "new call survives reopen with input" true (Native.equal_state (Native.Active call) (read reopened))

let test_retired_cut_native_refusals_keep_input () =
  List.iter (fun recovery -> with_store @@ fun _path store operation ->
    bind store operation (make_call operation);
    Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
    terminal store operation recovery;
    let observed=read store in
    let call=make_call ~id:next_call_id ~seed:2 operation in
    let try_bind observed=Keeper_chat_native_call.bind_direct_input_checkpoint store ~now:5. ~operation_id
        ~execution_digest:operation.Operation.execution_digest ~observed ~call
        ~observed_input:(Some (checkpoint 1)) ~checkpoint:(checkpoint_of_bytes ~turn_count:1 101) in
    rejected "stale native state admitted cut" (try_bind Native.No_native_call);
    (match recovery with
     | Agent.Operator_repair_required Effect_outcome_unknown ->
       rejected "unknown effect admitted cut" (try_bind observed)
     | Retire -> try_bind observed |> ok |> input_updated);
    match recovery with
    | Agent.Operator_repair_required Effect_outcome_unknown ->
      check_input "unknown effect preserves input" (Some (checkpoint 1)) store;
      check bool "unknown native evidence remains" true (Native.equal_state observed (read store))
    | Retire -> check_input "verified retire binding commits cut" (Some (checkpoint_of_bytes ~turn_count:1 101)) store)
    [Agent.Retire; Agent.Operator_repair_required Agent.Effect_outcome_unknown]

let test_history_clear_guards_and_exact_commit () = with_store @@ fun path store operation ->
  let trace_id = (checkpoint 1).Keeper_checkpoint_ref.trace_id in
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
  rejected "running operation admitted history clear" (Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id);
  bind store operation (make_call operation);
  rejected "active native call admitted history clear" (Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id);
  terminal store operation Agent.Retire;
  rejected "unacknowledged terminal admitted history clear" (Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id);
  ignore (Keeper_chat_operation_settlement.succeed_running store ~now:4. ~operation_id ~outcome_ref:"actual-owner-acceptance" |> ok);
  check bool "normal Owner terminal really acknowledges native call" true
    (Native.equal_state Native.No_native_call (read store));
  check bool "settled original input is admitted exactly" true
    (Option.equal Keeper_checkpoint_ref.equal (Some (checkpoint 1))
      (Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id |> ok));
  let cleared=checkpoint_of_bytes ~turn_count:1 300 in
  rejected "an observed input row was deleted" (Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint store
    ~trace_id ~observed:(Some (checkpoint 1)) ~checkpoint:None);
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  rejected "precommit failure became clear success" (Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint store
    ~trace_id ~observed:(Some (checkpoint 1)) ~checkpoint:(Some cleared));
  check_input "precommit failure preserves old input" (Some (checkpoint 1)) store;
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  rejected "uncertain clear became success" (Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint store
    ~trace_id ~observed:(Some (checkpoint 1)) ~checkpoint:(Some cleared));
  check_input "uncertain clear keeps actual installed owner" (Some cleared) store;
  check int "uncertain clear releases no retained bytes" 0 (List.length (Keeper_chat_operation_store.take_released_checkpoints store));
  (match Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint store ~trace_id
    ~observed:(Some (checkpoint 1)) ~checkpoint:(Some cleared) |> ok with
   | Keeper_chat_input_checkpoint.Input_checkpoint_source_changed (Input_observed actual) ->
     check bool "stale clear observes actual owner" true (Keeper_checkpoint_ref.equal cleared actual)
   | Input_checkpoint_source_changed (Input_unobserved | Prior_input_unavailable) | Input_checkpoint_updated ->
     fail "stale clear witness replayed");
  with_reopened path store @@ fun reopened ->
  check_input "clear owner survives journal reopen" (Some cleared) reopened;
  Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint reopened ~trace_id ~observed:(Some cleared)
    ~checkpoint:(Some (checkpoint 2)) |> ok |> input_updated

(* With no operation running, an execution that has not settled still refuses
   the clear: a call a restart left to resume, and a suspended continuation. *)
let test_an_unsettled_execution_refuses_history_clear () =
  let trace_id=(checkpoint 1).Keeper_checkpoint_ref.trace_id in
  let refused label store =
    rejected (label ^ " admitted the clear") (Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id);
    rejected (label ^ " published the clear") (Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint store
      ~trace_id ~observed:(Some (checkpoint 1)) ~checkpoint:(Some (checkpoint 2)));
    check_input (label ^ " keeps the input") (Some (checkpoint 1)) store in
  (with_store @@ fun path store operation ->
   Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
   bind store operation (make_call operation);
   with_reopened path store @@ fun reopened ->
   check int "the restart leaves the active call to resume" 0
     (List.length (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4. |> ok));
   refused "a call left to resume" reopened);
  with_store @@ fun _path store operation ->
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
  ignore (Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:4. ~operation_id
            ~execution_digest:operation.Operation.execution_digest
            ~checkpoint:(Keeper_semantic_execution.Agent_core (checkpoint 3)) |> ok);
  refused "a suspended continuation" store

let test_a_settled_unknown_effect_admits_history_clear () = with_store @@ fun _path store operation ->
  let trace_id=(checkpoint 1).Keeper_checkpoint_ref.trace_id in
  Keeper_chat_input_checkpoint.update_input_checkpoint store ~observed:None ~checkpoint:(checkpoint 1) |> ok |> input_updated;
  bind store operation (make_call operation);
  terminal store operation (Agent.Operator_repair_required Agent.Effect_outcome_unknown);
  ignore (Keeper_chat_operation_settlement.fail_running store ~now:4. ~operation_id ~kind:Operation.Turn_exception
    ~detail:"unknown effect" ~outcome_ref:None |> ok);
  let before=read store in
  check bool "the settled execution admits the clear" true
    (Option.equal Keeper_checkpoint_ref.equal (Some (checkpoint 1))
      (Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id |> ok));
  Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint store ~trace_id ~observed:(Some (checkpoint 1))
    ~checkpoint:(Some (checkpoint 2)) |> ok |> input_updated;
  check_input "the clear publishes its input" (Some (checkpoint 2)) store;
  check bool "the unknown-effect receipt survives the clear" true (Native.equal_state before (read store))

let () = run "native-call-owner-store" ["input ownership", [
  test_case "history clear requires actual settlement and preserves commit uncertainty" `Quick test_history_clear_guards_and_exact_commit;
  test_case "an unsettled execution refuses history clear" `Quick test_an_unsettled_execution_refuses_history_clear;
  test_case "a settled unknown effect admits history clear" `Quick test_a_settled_unknown_effect_admits_history_clear;
  test_case "retired response cut binds input and native authority atomically" `Quick test_retired_cut_bind_and_input_owner_are_atomic;
  test_case "stale native and unknown effects preserve input" `Quick test_retired_cut_native_refusals_keep_input;
  test_case "unknown prior input never becomes fresh or releases evidence" `Quick
    test_prior_history_never_becomes_unobserved_or_releasable;
  test_case "closed stores refuse each input writer with a typed error" `Quick test_input_writes_on_closed_store_are_typed;
  test_case "same turn bytes, trace and source turn are exact" `Quick test_input_identity_is_not_an_ordinal;
  test_case "input owner survives retirement and reopen" `Quick test_input_owner_survives_retirement_and_reopen;
  test_case "input and native checkpoint commit atomically" `Quick test_input_and_native_checkpoint_commit_atomically;
  test_case "input owner shares native retained liveness" `Quick test_input_retention_shares_native_liveness];
  "recovery", [
  test_case "openers preserve fresh and current mixed native records" `Quick test_openers_accept_fresh_and_current_native_records;
  test_case "openers and preflight refuse mixed unsupported records without writes" `Quick test_openers_refuse_mixed_unsupported_records;
  test_case "openers and preflight identify a mismatched settled index" `Quick test_openers_refuse_semantic_index_mismatch;
  test_case "read-only history resolves the stored batch execution" `Quick test_batch_history_uses_the_stored_execution_leader;
  test_case "completed history keeps every call and original trace after reopen" `Quick test_completed_history_keeps_every_call_after_reopen;
  test_case "history shares native Bind commit and rejects retired reactivation" `Quick test_history_uses_the_native_bind_transaction;
  test_case "active restart preserves exact admission" `Quick test_active_restart_preserves_seed_and_exact_identity;
  test_case "active calls cover Running and requeued operations" `Quick
    test_active_calls_cover_running_and_requeued_operations;
  test_case "terminal restart keeps its receipt without dispatch" `Quick test_terminal_restart_never_dispatches;
  test_case "restart without a native call leaves the failure unclassified" `Quick test_restart_without_native_call;
  test_case "store recovery closes the call and classifies the batch atomically" `Quick
    test_store_recovery_closes_and_classifies_the_batch_atomically;
  test_case "a journal terminal is interrupted at boot instead of requeued" `Quick test_journal_terminal_gates_active_restart;
  test_case "startup preserves Active Running until the journal is observed" `Quick test_startup_defers_active_until_journal_observed;
  test_case "restart observation refuses a changed call and revision" `Quick test_restart_observation_rejects_changed_call;
  test_case "restart observation cannot cross Store handles" `Quick test_restart_observation_cannot_cross_store_handles;
  test_case "restart observation refuses duplicate operation identity" `Quick test_restart_observation_rejects_duplicate_identity;
  test_case "a call without a journal terminal keeps resuming" `Quick test_journal_gate_keeps_a_resumable_active_restart;
  test_case "an unreadable journal ends the operation as an unknown effect" `Quick
    test_journal_gate_read_failure_ends_the_operation;
  test_case "unknown effect survives settlement and rejects retry" `Quick test_unknown_effect_survives_failure_and_rejects_retry;
  test_case "native failure preserves stronger evidence" `Quick test_native_failure_preserves_stronger_evidence;
  test_case "settling an active call is a precondition, not corruption" `Quick test_settling_an_active_call_is_a_precondition_not_corruption;
  test_case "unknown-effect receipt lets the operation fail but not complete" `Quick test_unknown_effect_receipt_lets_the_operation_fail_but_not_complete;
  test_case "cancelling a requeued operation closes its Active call" `Quick
    test_cancel_closes_the_active_call_of_a_requeued_operation;
  test_case "a restart goes on between two calls" `Quick test_a_restart_goes_on_between_two_calls;
  test_case "a call whose journal failed goes on" `Quick test_a_failed_journal_goes_on_after_a_restart;
  test_case "a cancel between two calls ends the request" `Quick test_a_cancel_between_two_calls_ends_the_request;
  test_case "a call called off is not gone on from" `Quick test_a_call_called_off_is_not_gone_on_from;
  test_case "an official client ends what a restart goes on from" `Quick
    test_an_official_client_ends_what_a_restart_goes_on_from;
  test_case "a requeued call keeps its place against an interactive request" `Quick
    test_a_requeued_call_keeps_its_place;
  test_case "retired call replacement and Owner acknowledgement" `Quick test_retired_replacement_is_atomic_and_normal_receipt_acknowledges;
  test_case "checkpoint deferral acknowledges only committed retirement" `Quick test_checkpoint_deferral_acknowledges_only_committed_retirement;
  test_case "checkpoint CAS, digest and commit readback" `Quick test_stale_checkpoint_digest_and_commit_readback];
  "checkpoint release", [
  test_case "a native commit releases what it stopped naming" `Quick test_a_native_commit_releases_what_it_stopped_naming;
  test_case "a replacement seeded from the retired checkpoint keeps it" `Quick
    test_a_replacement_seeded_from_the_retired_checkpoint_keeps_it;
  test_case "settlement releases the retired call" `Quick test_settlement_releases_the_retired_call;
  test_case "a failure settlement releases the retired call" `Quick test_failure_settlement_releases_the_retired_call;
  test_case "a suspend keeps the checkpoint it names" `Quick test_a_suspend_keeps_the_checkpoint_it_names;
  test_case "a reference another execution names is kept" `Quick test_a_reference_another_execution_names_is_kept;
  test_case "only a committed transaction releases" `Quick test_only_a_committed_transaction_releases;
  test_case "a restart settlement releases the receipt's checkpoints" `Quick
    test_a_restart_settlement_releases_the_receipt_checkpoints;
  test_case "an unknown-effect failure releases its checkpoints" `Quick
    test_an_unknown_effect_failure_releases_its_checkpoints;
  test_case "the release selection matches the sweep" `Quick test_the_release_selection_matches_the_sweep]]
