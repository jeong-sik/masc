open Alcotest
module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution
let ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
let require = function Ok value -> value | Error _ -> fail "invalid fixture"
let rejected = function Error _ -> () | Ok _ -> fail "invalid transition accepted"
let id value = Operation.Operation_id.of_string value |> require
let original = id "original-gate-operation"
let other = id "independent-operation"
let input = Operation.canonical_json (`Assoc ["message", `String "complete original task";
  "attachments", `List [`String "original-evidence"]; "channel", `String "original-channel";
  "task", `String "original-task"]) |> require
let source = `Assoc ["kind", `String "dashboard"]
let fixture_checkpoint marker =
  Agent_core.Checkpoint.{ provider_binding = None;
    version=checkpoint_version;session_id="original-trace";agent_name="gate-fixture";model="fixture";
    system_prompt=None;messages=[Agent_core.Types.user_msg marker];usage=Agent_core.Types.empty_usage;
    turn_count=3;created_at=1000.;tools=[];tool_choice=None;disable_parallel_tool_use=false;
    temperature=None;top_p=None;top_k=None;min_p=None;enable_thinking=None;preserve_thinking=None;
    response_format=Agent_core.Types.Off;reasoning_effort=None;cache_system_prompt=false;
    context=Agent_core.Context.create_sync ();pending_input = None; working_context=None}
(* A Gate keeps a checkpoint head, named by its content digest. *)
let head_plan (checkpoint : Agent_core.Checkpoint.t) =
  Agent_core.Checkpoint_objects.(plan_save (create_memo ()) Turn_closes checkpoint) |> require
let canonical_bytes marker = (head_plan (fixture_checkpoint marker)).head_bytes
let checkpoint marker = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "original-trace" |> require)
    ~turn_count:3 ~sha256:(head_plan (fixture_checkpoint marker)).content |> require
let obligation = Semantic.gate_obligation ~approval_id:"approval-original"
    ~tool_name:"tool_execute" ~input_hash:(Agent_core_sha256.digest_string "original tool input") |> require
let waiting = Semantic.gate_wait ~checkpoint:(checkpoint "input and effect references") ~obligations:[obligation] |> require
let preparation_source = function
  | Semantic.Agent_core reference -> Semantic.Prepared_agent_core {reference;canonical_checkpoint_bytes=canonical_bytes "input and effect references"}
  | Semantic.Official_client checkpoint -> Semantic.Prepared_official_client checkpoint
let preparation : Semantic.gate_preparation = preparation_source waiting.checkpoint
let with_path f =
  let root = Filename.temp_dir "gate-wait-" "" in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.For_testing.clear_commit_fault (); Fs_compat.remove_tree root)
    (fun () -> f (Filename.concat root Keeper_chat_operation_store.database_file))
let with_store path f =
  let store = Keeper_chat_operation_store.open_or_create ~path |> ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> ok) (fun () -> f store)
let claim store = Keeper_chat_operation_queue.claim_next store ~now:2. |> ok
let admit store =
  Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:original ~source ~input |> ok |> ignore;
  match claim store with Some value -> value | None -> fail "original input not claimed"
let suspend store operation = Keeper_chat_gate_wait.defer_direct_gate store ~now:3. ~operation_id:original
    ~execution_digest:operation.Operation.execution_digest ~waiting |> ok
let get store = match Keeper_chat_operation_store.get store original |> ok with Some value -> value | None -> fail "original operation lost"

let test_gate_release_goes_behind_waiting_input decision () = with_path (fun path -> with_store path (fun store ->
  let operation=admit store in
  ignore (suspend store operation);
  check bool "unresolved gate cannot claim" true (Keeper_chat_operation_queue.claim_next store ~now:4. |> ok=None);
  Keeper_chat_operation_queue.submit store ~now:5. ~operation_id:other ~source ~input |> ok |> ignore;
  let resolution={Semantic.obligation;decision} in
  Keeper_chat_gate_wait.resolve_direct_gate store ~now:6. ~operation_id:original ~resolution |> ok |> ignore;
  let third=id "gate-release-third" in
  Keeper_chat_operation_queue.submit store ~now:7. ~operation_id:third ~source ~input |> ok |> ignore;
  Keeper_chat_gate_wait.resolve_direct_gate store ~now:8. ~operation_id:original ~resolution |> ok |> ignore;
  let run now expected =
    let row=Keeper_chat_operation_queue.claim_next store ~now |> ok |> Option.get in
    check bool "gate release preserves durable queue order" true
      (Operation.Operation_id.equal expected row.operation_id) in
  run 9. other;
  Keeper_chat_operation_settlement.succeed_running store ~now:10. ~operation_id:other ~outcome_ref:"independent result" |> ok |> ignore;
  run 11. original;
  Keeper_chat_gate_wait.resume_direct_gate store ~now:12. ~operation_id:original ~waiting ~resolution |> ok;
  Keeper_chat_gate_wait.discharge_direct_gate store ~now:13. ~operation_id:original ~obligation |> ok;
  Keeper_chat_operation_settlement.succeed_running store ~now:14. ~operation_id:original ~outcome_ref:"resolved original" |> ok |> ignore;
  run 15. third;
  Keeper_chat_operation_settlement.succeed_running store ~now:16. ~operation_id:third ~outcome_ref:"third result" |> ok |> ignore))

(* A claimed request goes on or ends with the answer it was given. Asking it to
   wait for the same approvals again would hold it for an answer that has
   already come. *)
let test_a_recorded_answer_is_not_taken_back () = with_path (fun path -> with_store path (fun store ->
  let operation = admit store in
  suspend store operation |> ignore;
  let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
  Keeper_chat_gate_wait.resolve_direct_gate store ~now:4. ~operation_id:original ~resolution |> ok |> ignore;
  let claimed = claim store |> Option.get in
  rejected (Keeper_chat_gate_wait.defer_direct_gate store ~now:5. ~operation_id:original
    ~execution_digest:claimed.Operation.execution_digest ~waiting);
  check bool "the claimed request still has its answer" true
    (match Keeper_chat_gate_wait.direct_gate_state store ~operation_id:original |> ok with
     | Some state -> state.resolution = Some resolution
     | None -> false)))

(* The intake of an autonomous turn asks the stored request whose decision it
   holds: where the request is, and whether it still names the approval. One
   that was cancelled while it waited does, also when its stop was not saved
   whole and it knew the approval by its id alone. One that received the
   decision does not. *)
let test_an_ended_request_answers_for_its_approval () =
  let shown path =
    Keeper_chat_operation_inspection.inspect_request_approvals ~path ~operation_id:original |> ok
    |> Option.map (fun (request : Keeper_chat_operation_inspection.request_approvals) ->
      Operation.State_name.to_wire (Operation.state_name request.request_state),
      List.mem obligation.Semantic.approval_id request.approval_ids, request.handed_over) in
  let facts = option (triple string bool bool) in
  with_path (fun path ->
    check facts "no store has the request" None (shown path);
    with_store path (fun store ->
      let operation = admit store in
      check facts "it runs and has not stopped" (Some ("Running", false, false)) (shown path);
      rejected (Keeper_chat_operation_settlement.hand_over_running store ~now:2. ~operation_id:original
        ~outcome_ref:"it asked for no approval");
      suspend store operation |> ignore;
      check facts "it waits" (Some ("Queued", true, false)) (shown path);
      Keeper_chat_operation_settlement.cancel_queued store ~now:4. ~operation_id:original |> ok |> ignore;
      check facts "it was cancelled" (Some ("Cancelled", true, false)) (shown path)));
  with_path (fun path -> with_store path (fun store ->
    let operation = admit store in
    Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
      ~execution_digest:operation.Operation.execution_digest
      ~binding:(Semantic.gate_binding ~preparation ~approval_ids:[obligation.approval_id] ~obligations:[]
        ~runtime_suffix:None |> require)
      ~diagnostic:"the approval could not be read" |> ok |> ignore;
    check facts "it waits, and its stop is not saved whole" (Some ("Queued", true, false)) (shown path);
    Keeper_chat_operation_settlement.cancel_queued store ~now:4. ~operation_id:original |> ok |> ignore;
    check facts "it was cancelled there" (Some ("Cancelled", true, false)) (shown path)));
  with_path (fun path -> with_store path (fun store ->
    let operation = admit store in
    suspend store operation |> ignore;
    let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:4. ~operation_id:original ~resolution |> ok |> ignore;
    claim store |> ignore;
    Keeper_chat_gate_wait.resume_direct_gate store ~now:5. ~operation_id:original ~waiting ~resolution |> ok;
    check facts "it goes on" (Some ("Running", true, false)) (shown path);
    Keeper_chat_gate_wait.discharge_direct_gate store ~now:6. ~operation_id:original ~obligation |> ok;
    rejected (Keeper_chat_operation_settlement.hand_over_running store ~now:7. ~operation_id:original
      ~outcome_ref:"nothing is left to hand over");
    Keeper_chat_operation_settlement.succeed_running store ~now:7. ~operation_id:original ~outcome_ref:"answered" |> ok |> ignore;
    check facts "it finished" (Some ("Succeeded", false, false)) (shown path)));
  (* The conversation of the request cannot go on, before the run starts or when
     its client refuses it. The request did not fail, it cannot be recorded as
     answered, and the next turn still finds the decision under its name. *)
  List.iter (fun started -> with_path (fun path ->
    with_store path (fun store ->
      let operation = admit store in
      suspend store operation |> ignore;
      let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
      Keeper_chat_gate_wait.resolve_direct_gate store ~now:4. ~operation_id:original ~resolution |> ok |> ignore;
      claim store |> ignore;
      if started then
        Keeper_chat_gate_wait.resume_direct_gate store ~now:5. ~operation_id:original ~waiting ~resolution |> ok;
      rejected (Keeper_chat_operation_settlement.succeed_running store ~now:6. ~operation_id:original
        ~outcome_ref:"answered");
      Keeper_chat_operation_settlement.hand_over_running store ~now:6. ~operation_id:original
        ~outcome_ref:"left to the next turn" |> ok |> ignore);
    with_store path (fun store ->
      check facts "it was handed over" (Some ("Succeeded", true, true)) (shown path);
      check bool "it does not come back" true (claim store = None)))) [ false; true ]

let test_wait_restart_resolution decision () = with_path (fun path ->
  with_store path (fun store ->
    let operation = admit store in
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
    suspend store operation |> ignore;
    let before_priority = get store in
    (match Keeper_chat_operation_queue.move_queued_to_front store ~now:4. ~operation_id:original with
     | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
     | _ -> fail "priority bypassed an unresolved approval");
    check bool "priority refusal preserves the original approval and input" true (get store = before_priority);
    check bool "unresolved wait is not claimable" false (Keeper_chat_operation_queue.has_claimable_queued store ~now:4. |> ok);
    check bool "no repeated waiting child" true (claim store = None);
    Keeper_chat_operation_queue.submit store ~now:4. ~operation_id:other ~source ~input:(`String "independent work") |> ok |> ignore;
    let independent = match claim store with Some value -> value | None -> fail "independent work was blocked" in
    check bool "later independent input claims" true (Operation.Operation_id.equal other independent.operation_id);
    Keeper_chat_operation_settlement.succeed_running store ~now:5. ~operation_id:other ~outcome_ref:"independent-result" |> ok |> ignore);
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:6. |> ok |> ignore;
    check bool "complete original input survives owner restart" true ((get store).input = Some input);
    let restored = Keeper_chat_gate_wait.direct_gate_state store ~operation_id:original |> ok in
    check bool "the Gate wait survives SQLite restart" true
      (match restored with Some state -> Semantic.equal_gate_wait state.waiting waiting | None -> false);
    let wrong = Semantic.gate_obligation ~approval_id:"unrelated-approval" ~tool_name:obligation.tool_name
      ~input_hash:obligation.input_hash |> require in
    rejected (Keeper_chat_gate_wait.resolve_direct_gate store ~now:7. ~operation_id:original
      ~resolution:{Semantic.obligation=wrong; decision});
    check bool "unrelated resolution cannot schedule original request" true (claim store = None);
    let resolution = {Semantic.obligation; decision} in
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:8. ~operation_id:original ~resolution |> ok |> ignore;
    let operation = match claim store with Some value -> value | None -> fail "exact resolution did not requeue original input" in
    check bool "same original request resumes" true (Operation.Operation_id.equal original operation.operation_id);
    let changed = Semantic.gate_wait ~checkpoint:(checkpoint "another invocation") ~obligations:[obligation] |> require in
    rejected (Keeper_chat_gate_wait.resume_direct_gate store ~now:9. ~operation_id:original ~waiting:changed ~resolution);
    let told () = Keeper_chat_gate_wait.direct_gate_told store ~operation_id:original |> ok in
    check bool "a claimed request has not gone on yet" true (told () = None);
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
    Keeper_chat_gate_wait.resume_direct_gate store ~now:9. ~operation_id:original ~waiting ~resolution |> ok;
    check bool "it went on with its decision and owes it" true (told () = Some obligation);
    rejected (Keeper_chat_operation_settlement.succeed_running store ~now:10. ~operation_id:original ~outcome_ref:"premature-success");
    Keeper_chat_gate_wait.discharge_direct_gate store ~now:11. ~operation_id:original ~obligation |> ok;
    check bool "it owes nothing more" true (told () = None);
    Keeper_chat_operation_settlement.succeed_running store ~now:12. ~operation_id:original ~outcome_ref:"actual-original-result" |> ok |> ignore))

(* A run that did not use the approval is over, and the request goes on: on
   another runtime, and then from a checkpoint. It owes the approval all the
   way, across a restart too, and it cannot finish before it is past it. *)
let test_a_request_that_goes_on_takes_its_approval_along () = with_path (fun path ->
  let told store = Keeper_chat_gate_wait.direct_gate_told store ~operation_id:original |> ok in
  let claimed store = match claim store with Some operation -> operation | None -> fail "the request cannot go on" in
  let continuation = Semantic.runtime_retry ~not_before:None ~checkpoint:(checkpoint "replay and failed provider")
      ~assignment_id:"frozen" ~failed_runtime_id:"first" ~next_runtime_id:"alternate" ~later_runtime_ids:[] |> require in
  let saved = Semantic.Agent_core (checkpoint "stopped for newer work") in
  with_store path (fun store ->
    suspend store (admit store) |> ignore;
    let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:4. ~operation_id:original ~resolution |> ok |> ignore;
    let operation = claimed store in
    Keeper_chat_gate_wait.resume_direct_gate store ~now:5. ~operation_id:original ~waiting ~resolution |> ok;
    Keeper_chat_retry_wait.defer_direct_runtime_retry store ~now:6. ~operation_id:original
      ~execution_digest:operation.Operation.execution_digest ~continuation |> ok |> ignore);
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:7. |> ok |> ignore;
    check bool "the original request is kept" true ((get store).input = Some input);
    check bool "it waits for another runtime with its approval" true (told store = Some obligation);
    let operation = claimed store in
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now:8. ~operation_id:original ~observed:continuation |> ok;
    check bool "the next runtime has the approval" true (told store = Some obligation);
    Keeper_chat_checkpoint_wait.defer_direct_checkpoint store ~now:9. ~operation_id:original
      ~execution_digest:operation.Operation.execution_digest ~checkpoint:saved |> ok |> ignore;
    check bool "it waits at a checkpoint with its approval" true (told store = Some obligation);
    claimed store |> ignore;
    Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now:10. ~operation_id:original ~observed:saved |> ok;
    check bool "it goes on from there with its approval" true (told store = Some obligation);
    rejected (Keeper_chat_operation_settlement.succeed_running store ~now:11. ~operation_id:original ~outcome_ref:"premature-success");
    Keeper_chat_gate_wait.discharge_direct_gate store ~now:12. ~operation_id:original ~obligation |> ok;
    check bool "it owes nothing more" true (told store = None);
    Keeper_chat_operation_settlement.succeed_running store ~now:13. ~operation_id:original ~outcome_ref:"actual-original-result" |> ok |> ignore))

(* A restart takes the run away that went on with the decision. The request
   takes its input again and is told the decision again, which it still owes:
   it cannot finish before it is past the approval. *)
let test_a_cut_run_leaves_its_approval_to_the_next () = with_path (fun path ->
  with_store path (fun store ->
    suspend store (admit store) |> ignore;
    let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:4. ~operation_id:original ~resolution |> ok |> ignore;
    claim store |> ignore;
    Keeper_chat_gate_wait.resume_direct_gate store ~now:5. ~operation_id:original ~waiting ~resolution |> ok);
  with_store path (fun store ->
    let told () = Keeper_chat_gate_wait.direct_gate_told store ~operation_id:original |> ok in
    check int "the restart fails nothing" 0
      (List.length (Keeper_chat_operation_settlement.settle_running_without_executor
         ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:6. |> ok));
    let again = claim store |> Option.get in
    check bool "the run takes the admitted input" true (again.input = Some input);
    check bool "it is told the decision and owes it" true (told () = Some obligation);
    rejected (Keeper_chat_operation_settlement.succeed_running store ~now:7. ~operation_id:original ~outcome_ref:"premature-success");
    Keeper_chat_gate_wait.discharge_direct_gate store ~now:8. ~operation_id:original ~obligation |> ok;
    check bool "it owes nothing more" true (told () = None);
    Keeper_chat_operation_settlement.succeed_running store ~now:9. ~operation_id:original ~outcome_ref:"actual-original-result" |> ok |> ignore))

let test_unconfirmed_checkpoint_survives_restart () = with_path (fun path ->
  with_store path (fun store ->
    let operation = admit store in
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
    Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
      ~execution_digest:operation.execution_digest
      ~binding:(Semantic.gate_binding ~preparation ~approval_ids:[obligation.approval_id] ~obligations:[obligation]
        ~runtime_suffix:None |> require)
      ~diagnostic:"retained checkpoint could not be installed" |> ok |> ignore;
    check bool "checkpoint-less request is nonclaimable" true (claim store = None));
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:6. |> ok |> ignore;
    check bool "full original input survives restart" true ((get store).input = Some input);
    check bool "exact effect identity survives restart" true
      ((Keeper_chat_gate_wait.direct_gate_obligations store ~operation_id:original |> ok) = [obligation]);
    rejected (Keeper_chat_gate_wait.resolve_direct_gate store ~now:7. ~operation_id:original
      ~resolution:{Semantic.obligation; decision=Semantic.Gate_approved});
    check bool "approval alone cannot manufacture a checkpoint" true (claim store = None);
    Keeper_chat_operation_queue.submit store ~now:8. ~operation_id:other ~source ~input:(`String "independent work") |> ok |> ignore;
    check bool "independent work remains claimable" true
      (match claim store with Some operation -> Operation.Operation_id.equal other operation.operation_id | None -> false)))

let test_fresh_gate_and_runtime_retry_restart () = with_path (fun path ->
  let reference = checkpoint "same original input completed effects and frozen runtime suffix" in
  let retry = Semantic.runtime_retry ~not_before:None ~checkpoint:reference ~assignment_id:"original-runtime-assignment"
    ~failed_runtime_id:"primary" ~next_runtime_id:"alternate" ~later_runtime_ids:["last"] |> require in
  let waiting = Semantic.gate_wait_with_runtime_retry ~checkpoint:reference ~obligations:[obligation]
    ~runtime_retry:retry |> require in
  rejected (Semantic.gate_wait_with_runtime_retry ~checkpoint:(checkpoint "different input")
    ~obligations:[obligation] ~runtime_retry:retry);
  with_store path (fun store ->
    let operation = admit store in
    Keeper_chat_gate_wait.defer_direct_gate store ~now:3. ~operation_id:original ~execution_digest:operation.execution_digest
      ~waiting |> ok |> ignore;
    check bool "runtime retry cannot bypass pending Gate" true (claim store = None));
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok |> ignore;
    let observed = match Keeper_chat_gate_wait.direct_gate_state store ~operation_id:original |> ok with
      | Some state -> state | None -> fail "simultaneous obligations lost on restart" in
    check bool "frozen checkpoint and runtime assignment survive restart" true
      (Semantic.equal_gate_wait waiting observed.waiting);
    check bool "original input retained" true ((get store).input=Some input);
    check bool "restart does not bypass Gate" true (claim store = None);
    let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:5. ~operation_id:original ~resolution |> ok |> ignore;
    ignore (claim store);
    Keeper_chat_gate_wait.resume_direct_gate store ~now:6. ~operation_id:original ~waiting ~resolution |> ok;
    check bool "Gate effect identity survives runtime admission" true
      ((Keeper_chat_gate_wait.direct_gate_obligations store ~operation_id:original |> ok) = [obligation])))

let test_unbound_gate_and_runtime_survive_restart () = with_path (fun path ->
  let runtime_suffix = Semantic.runtime_suffix ~assignment_id:"frozen-original" ~failed_runtime_id:"first"
    ~next_runtime_id:"next" ~later_runtime_ids:["last"] |> require in
  let binding = Semantic.gate_binding ~preparation ~approval_ids:["producer-created-approval"] ~obligations:[]
    ~runtime_suffix:(Some runtime_suffix) |> require in
  with_store path (fun store ->
    let operation = admit store in
    Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
      ~execution_digest:operation.execution_digest ~binding ~diagnostic:"Gate authority unavailable" |> ok |> ignore);
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok |> ignore;
    check bool "unbound Gate and frozen suffix survive restart" true
      ((Keeper_chat_gate_wait.direct_gate_binding store ~operation_id:original |> ok) = Some binding);
    check bool "original task attachments and channel retained" true ((get store).input=Some input);
    check bool "no model claim without binding authority" true (claim store = None)))

(* The binding, its obligations and its diagnostic come from the caller, and the
   transition rule refuses a blank diagnostic. That refusal has to read as bad
   input: [Integrity_error] is how this store says its own record is broken, and
   an owner that sees it stops trusting the database rather than the request. *)
let test_refused_binding_reads_as_input_not_corruption () = with_path (fun path ->
  let binding = Semantic.gate_binding ~preparation ~approval_ids:[obligation.approval_id]
    ~obligations:[obligation] ~runtime_suffix:None |> require in
  with_store path (fun store ->
    let operation = admit store in
    (match Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
             ~execution_digest:operation.Operation.execution_digest ~binding ~diagnostic:"" with
     | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
     | Error error -> fail ("a refused binding reported " ^ Keeper_chat_operation_store.error_to_string error)
     | Ok _ -> fail "a blank diagnostic was accepted");
    check bool "the claimed operation survives a refused binding" true ((get store) = operation)))

let test_exact_source_reconciliation_after_restart () = with_path (fun path ->
  let unrecorded = Semantic.gate_binding ~preparation ~approval_ids:[obligation.approval_id]
    ~obligations:[] ~runtime_suffix:None |> require in
  let binding = Semantic.gate_binding_with_wait ~binding:unrecorded ~waiting |> require in
  with_store path (fun store ->
    let operation = admit store in
    let wrong_frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation other)) |> require in
    let native_wait = Semantic.official_client_gate_wait ~obligations:[obligation]
      ~checkpoint:{Semantic.client_kind=Semantic.Codex; runtime_id="native.fixture"; session_id="native-session";
        turn_id="native-turn"; tool_surface_sha256=Agent_core_sha256.digest_string "original tools";
        frame=wrong_frame} |> require in
    let wrong_binding = Semantic.gate_binding
      ~preparation:(preparation_source native_wait.checkpoint)
      ~approval_ids:[obligation.approval_id] ~obligations:[] ~runtime_suffix:None |> require in
    let wrong_binding = Semantic.gate_binding_with_wait ~binding:wrong_binding ~waiting:native_wait |> require in
    (match Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
       ~execution_digest:operation.execution_digest ~binding:wrong_binding ~diagnostic:"wrong native scope" with
     | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
     | Error error -> fail ("wrong scope poisoned store: " ^ Keeper_chat_operation_store.error_to_string error)
     | Ok _ -> fail "another operation's native scope was persisted");
    check bool "rejected binding preserves the original running operation" true
      ((get store) = operation);
    Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
      ~execution_digest:operation.execution_digest ~binding ~diagnostic:"retention fsync was not confirmed" |> ok |> ignore);
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok |> ignore;
    let observed = Keeper_chat_gate_wait.direct_gate_binding store ~operation_id:original |> ok |> Option.get in
    check bool "exact source survives SQLite restart" true
      (Option.fold ~none:false ~some:(Semantic.equal_gate_wait waiting) observed.unconfirmed_wait);
    rejected (Keeper_chat_gate_wait.reconcile_direct_gate_binding store ~now:5. ~operation_id:original
      ~binding:unrecorded ~waiting);
    let other_wait = Semantic.gate_wait ~checkpoint:(checkpoint "different bytes")
      ~obligations:[obligation] |> require in
    rejected (Keeper_chat_gate_wait.reconcile_direct_gate_binding store ~now:5. ~operation_id:original ~binding ~waiting:other_wait);
    check bool "unproven source cannot make the original claimable" true (claim store = None);
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
    Keeper_chat_gate_wait.reconcile_direct_gate_binding store ~now:6. ~operation_id:original ~binding ~waiting |> ok;
    check bool "confirmed retention alone does not bypass approval" true (claim store = None);
    Keeper_chat_operation_queue.submit store ~now:7. ~operation_id:other ~source ~input:(`String "independent peer request") |> ok |> ignore;
    let peer = claim store |> Option.get in
    check bool "independent peer progresses during approval wait" true (Operation.Operation_id.equal peer.operation_id other);
    Keeper_chat_operation_settlement.succeed_running store ~now:8. ~operation_id:other ~outcome_ref:"peer-effect-receipt" |> ok |> ignore;
    let resolution = {Semantic.obligation; decision=Semantic.Gate_approved} in
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:9. ~operation_id:original ~resolution |> ok |> ignore;
    let resumed = claim store |> Option.get in
    check bool "same original input is resumed" true (resumed.input = Some input);
    Keeper_chat_gate_wait.resume_direct_gate store ~now:10. ~operation_id:original ~waiting ~resolution |> ok;
    Keeper_chat_gate_wait.discharge_direct_gate store ~now:11. ~operation_id:original ~obligation |> ok;
    Keeper_chat_operation_settlement.succeed_running store ~now:12. ~operation_id:original ~outcome_ref:"original-exact-resume" |> ok |> ignore))

let test_unprepared_source_reconciliation_after_restart () = with_path (fun path ->
  let preparation : Semantic.gate_preparation = preparation_source waiting.checkpoint in
  let binding = Semantic.gate_binding ~preparation ~approval_ids:[obligation.approval_id]
    ~obligations:[] ~runtime_suffix:None |> require in
  with_store path (fun store ->
    let operation = admit store in
    Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now:3. ~operation_id:original
      ~execution_digest:operation.execution_digest ~binding ~diagnostic:"authority unavailable before source preparation"
      |> ok |> ignore);
  with_store path (fun store ->
    Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:4. |> ok |> ignore;
    let observed = Keeper_chat_gate_wait.direct_gate_binding store ~operation_id:original |> ok |> Option.get in
    check bool "original preparation survives SQLite restart without a wait" true
      (observed.preparation = preparation && observed.unconfirmed_wait = None);
    let wrong_reference = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "another-session" |> require)
      ~turn_count:3 ~sha256:(Agent_core_sha256.digest_string "input and effect references") |> require in
    let wrong_session = Semantic.gate_wait ~checkpoint:wrong_reference
      ~obligations:[obligation] |> require in
    rejected (Keeper_chat_gate_wait.reconcile_direct_gate_binding store ~now:5. ~operation_id:original ~binding:observed ~waiting:wrong_session);
    check bool "wrong original identity cannot schedule replay" true (claim store = None);
    Keeper_chat_gate_wait.reconcile_direct_gate_binding store ~now:6. ~operation_id:original ~binding:observed ~waiting |> ok;
    check bool "repaired source still requires approval" true (claim store = None);
    Keeper_chat_gate_wait.resolve_direct_gate store ~now:7. ~operation_id:original
      ~resolution:{Semantic.obligation;decision=Semantic.Gate_approved} |> ok |> ignore;
    let resumed = claim store |> Option.get in
    check bool "repaired source schedules the same complete original input" true
      (Operation.Operation_id.equal original resumed.operation_id && resumed.input = Some input)))

let test_changed_preparation_bytes () =
  let source = Semantic.Prepared_agent_core {reference=checkpoint "original exact bytes";
    canonical_checkpoint_bytes=canonical_bytes "substituted bytes"} in
  rejected (Semantic.gate_binding ~preparation:source
    ~approval_ids:[obligation.approval_id] ~obligations:[] ~runtime_suffix:None)

let test_invalid_preparation_checkpoint () =
  (* A reference whose digest matches the bytes, so only what the bytes hold
     can refuse them. *)
  let named bytes sha256 =
    let reference = Keeper_checkpoint_ref.of_persisted ~trace_id:(Keeper_id.Trace_id.of_string "original-trace" |> require)
      ~turn_count:3 ~sha256 |> require in
    rejected (Semantic.gate_binding
      ~preparation:(Semantic.Prepared_agent_core {reference;canonical_checkpoint_bytes=bytes})
      ~approval_ids:[obligation.approval_id] ~obligations:[] ~runtime_suffix:None) in
  List.iter (fun bytes -> named bytes (Agent_core_sha256.digest_string bytes))
    ["not JSON";"{}"; Agent_core.Checkpoint.to_string (fixture_checkpoint "a whole checkpoint, not a head")];
  List.iter (fun checkpoint ->
    let plan = head_plan checkpoint in named plan.head_bytes plan.content)
    [{(fixture_checkpoint "valid") with session_id="another-session"};
     {(fixture_checkpoint "valid") with turn_count=4}]

let test_invalid_native_preparation () =
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
    (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation original)) |> require in
  let valid : Semantic.official_client_checkpoint =
    {client_kind=Semantic.Codex;runtime_id="native.fixture";session_id="original-session";
     turn_id="original-turn";tool_surface_sha256=Agent_core_sha256.digest_string "original tools";frame} in
  List.iter (fun checkpoint ->
    rejected (Semantic.gate_binding ~preparation:(Semantic.Prepared_official_client checkpoint)
      ~approval_ids:[obligation.approval_id] ~obligations:[] ~runtime_suffix:None))
    [{valid with runtime_id=""};{valid with session_id=" "};{valid with turn_id=""};
     {valid with frame=Keeper_repetition_snapshot.empty}]

let () = run "direct Gate waiting" ["journal", [
  test_case "approval releases behind waiting input once" `Quick (test_gate_release_goes_behind_waiting_input Semantic.Gate_approved);
  test_case "denial releases behind waiting input once" `Quick (test_gate_release_goes_behind_waiting_input (Semantic.Gate_denied "declined"));
  test_case "a lost approval releases behind waiting input once" `Quick (test_gate_release_goes_behind_waiting_input Semantic.Gate_record_lost);
  test_case "hash-valid pending payload must decode with its original identity" `Quick test_invalid_preparation_checkpoint;
  test_case "pending checkpoint bytes must match their exact reference" `Quick test_changed_preparation_bytes;
  test_case "native preparation rejects incomplete original identity" `Quick test_invalid_native_preparation;
  test_case "unprepared source recovers after restart" `Quick test_unprepared_source_reconciliation_after_restart;
  test_case "a refused Gate binding is bad input, not a broken store" `Quick test_refused_binding_reads_as_input_not_corruption;
  test_case "exact unconfirmed source is reconciled by CAS after restart" `Quick test_exact_source_reconciliation_after_restart;
  test_case "unbound Gate identity and runtime suffix survive restart" `Quick test_unbound_gate_and_runtime_survive_restart;
  test_case "fresh Gate and frozen runtime retry survive restart together" `Quick test_fresh_gate_and_runtime_retry_restart;
  test_case "unconfirmed checkpoint preserves input and effects across restart" `Quick test_unconfirmed_checkpoint_survives_restart;
  test_case "approval resumes same request after independent work and restart" `Quick (test_wait_restart_resolution Semantic.Gate_approved);
  test_case "denial remains explicit and cannot imply task success" `Quick (test_wait_restart_resolution (Semantic.Gate_denied "operator declined"));
  test_case "a lost approval survives restart as the answer" `Quick (test_wait_restart_resolution Semantic.Gate_record_lost);
  test_case "a recorded answer is not taken back" `Quick test_a_recorded_answer_is_not_taken_back;
  test_case "an ended request answers for its approval" `Quick test_an_ended_request_answers_for_its_approval;
  test_case "a request that goes on takes its approval along" `Quick test_a_request_that_goes_on_takes_its_approval_along;
  test_case "a cut run leaves its approval to the next" `Quick test_a_cut_run_leaves_its_approval_to_the_next]]
