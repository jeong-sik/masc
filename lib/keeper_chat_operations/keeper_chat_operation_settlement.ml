module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
module Schema = Keeper_chat_operation_schema
open Keeper_chat_operation_statement
open Result.Syntax
module Reducer = Keeper_chat_operation_reducer
module Id = Operation.Operation_id
module Semantic = Keeper_semantic_execution
module Receipt_wait_state = Keeper_receipt_wait_state
module Transaction = Keeper_chat_sqlite.Transaction

(* What the execution of a request that did not fail settles as. *)
type answered = Answered | Handed_over

let settle_direct_semantic store execution ~answered command =
  match execution with
  | None
  | Some {Semantic.phase = (Semantic.Preparing | Semantic.Settled _
      | Semantic.Recovering {origin = (Semantic.Unconfirmed_sources
          | Semantic.Confirmed_undispatched | Semantic.Interrupted_execution); _}); _} ->
    (match answered with
     | Answered -> Ok ()
     | Handed_over ->
       (* No wait for an approval is recorded here, so the next turn would find
          nothing under this request. *)
       Error (Keeper_chat_operation_store.Integrity_error
         "a request without a recorded approval cannot be handed over"))
  | Some ({Semantic.phase = (Semantic.Ready | Semantic.Running | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
      | Semantic.Recovering {origin = (Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Cut_call _ | Semantic.Runtime_retry _ | Semantic.Input_restart _ | Semantic.Gate_wait _ | Semantic.Gate_binding _ | Semantic.Input_wait _); _}); _} as recorded) ->
    let* now, terminal = match command with
      | Reducer.Cancel_queued {completed_at} -> Ok (completed_at, Semantic.Cancelled)
      | Reducer.Succeed_running {completed_at; _} ->
        Ok (completed_at, (match answered with
          | Answered -> Semantic.Completed
          | Handed_over -> Semantic.Handed_over))
      | Reducer.Fail_running {completed_at; failure} -> Ok (completed_at, Semantic.Failed failure.detail)
      | Reducer.Start _ | Reducer.Requeue_continuation | Reducer.Edit_queued _ | Reducer.Move_queued _ ->
        Error (Keeper_chat_operation_store.Integrity_error "nonterminal command cannot settle direct continuation") in
    (* An answer ends an execution that began. A request that is cancelled or
       fails before its dispatch ends without one. *)
    let* expected = match terminal with
      | Semantic.Completed | Semantic.Handed_over ->
        Keeper_chat_execution_record.begin_execution ~now (Some recorded)
        |> Result.map (fun (running : Keeper_chat_execution_record.running_execution) -> running.begun)
      | Semantic.Cancelled | Semantic.Failed _ -> Ok recorded in
    (* Retire is acknowledged by the operation's actual terminal transaction,
       never by the Core callback alone. Unknown outcomes keep their receipt. *)
    let* acknowledged = match expected.native_call with
      | Keeper_native_call.Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Agent_core.Agent.Retire; _}) ->
        Semantic.update_native_call ~now ~expected:expected.native_call
          ~replacement:Keeper_native_call.No_native_call expected
        |> Result.map_error (fun error -> Keeper_chat_operation_store.Integrity_error (Semantic.error_to_string error))
      | Keeper_native_call.Active call ->
        (match terminal with
         | Semantic.Cancelled ->
           (* Only cancelling a Queued operation settles as Cancelled. A
              Queued operation holds an Active call only after a restart
              settlement requeued it, and no executor holds that call. The
              cancel closes it in this transaction as an unknown effect: the
              call was cut off and nothing has read what it did. *)
           let* expected = Keeper_chat_execution_record.semantic_transition ~now
               Semantic.Resume_cut_call expected in
           let* replacement =
             Keeper_native_call.transition expected.native_call
               (Keeper_native_call.Terminal
                  { call_id = call.Keeper_native_call.call_id
                  ; disposition = Keeper_native_call.unknown_effect_disposition
                  })
             |> Result.map_error (fun detail -> Keeper_chat_operation_store.Integrity_error detail) in
           Semantic.update_native_call ~now ~expected:expected.native_call ~replacement expected
           |> Result.map_error (fun error -> Keeper_chat_operation_store.Integrity_error (Semantic.error_to_string error))
         | Semantic.Completed | Semantic.Handed_over | Semantic.Failed _ ->
           (* The Owner closes a running call before the operation's terminal.
              The transition below refuses one that is still Active. *)
           Ok expected)
      | Keeper_native_call.No_native_call | Keeper_native_call.Goes_on _
      | Keeper_native_call.Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Agent_core.Agent.Operator_repair_required _; _}) -> Ok expected in
    let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Settle terminal) acknowledged in
    Keeper_chat_execution_record.update_semantic store ~expected:recorded next
;;

let settle_batch_members_with_db ?issue db ~execution_id =
  let copy_issue = match issue with
    | None -> ""
    | Some _ -> ", failure_issue = leader.failure_issue"
  in
  let* () = with_statement db ~operation:"settle shared execution members"
    ("UPDATE operations SET state = leader.state, input_json = NULL, started_at = leader.started_at, \
      completed_at = leader.completed_at, outcome_ref = leader.outcome_ref, \
      failure_kind = leader.failure_kind, failure_detail = leader.failure_detail"
     ^ copy_issue
     ^ " FROM operations AS leader WHERE leader.operation_id = ? \
         AND leader.state IN ('succeeded', 'failed', 'cancelled') AND operations.state = 'queued' \
         AND operations.operation_id IN (SELECT operation_id FROM operation_batch_members \
           WHERE execution_id = leader.operation_id AND operation_id <> execution_id)") (fun stmt ->
      let* () = bind_text db stmt ~operation:"bind settled batch" 1 (Id.to_string execution_id) in
      expect_done db stmt ~operation:"settle shared execution members") in
  with_statement db ~operation:"release settled batch input"
    "UPDATE operation_batch_members SET admitted_input_json = NULL WHERE execution_id = ? AND admitted_input_json IS NOT NULL AND EXISTS (SELECT 1 FROM operations WHERE operation_id = execution_id AND state IN ('succeeded', 'failed', 'cancelled'))" (fun stmt ->
      let* () = bind_text db stmt ~operation:"bind settled batch input" 1 (Id.to_string execution_id) in
      expect_done db stmt ~operation:"release settled batch input")
;;

let failure_command ~now native_call (failure : Operation.failure) =
  let unresolved =
    match native_call with
    | Keeper_native_call.Terminal_unacknowledged (_, disposition) ->
      (match disposition.Agent_core.Agent.recovery with
       | Agent_core.Agent.Operator_repair_required Agent_core.Agent.Effect_outcome_unknown -> true
       | Agent_core.Agent.Retire -> false)
    | Keeper_native_call.No_native_call | Keeper_native_call.Active _ | Keeper_native_call.Goes_on _ -> false
  in
  let issue = Connector_laws.settlement_issue failure.issue unresolved in
  Reducer.Fail_running { completed_at = now; failure = { failure with issue } }
;;

let write_terminal_with_db db ~operation_id =
  let write ?issue sql bind_terminal =
    let* () = match issue with
      | None -> Ok ()
      | Some _ -> Schema.ensure_failure_issue db
    in
    let* () = with_statement db ~operation:"terminalize operation" sql (fun stmt ->
      let* () = bind_terminal stmt in
      let* () = expect_done db stmt ~operation:"terminalize operation" in
      if Sqlite3.changes db = 1 then Ok ()
      else Error (Keeper_chat_operation_store.Integrity_error "terminal operation changed during settlement")) in
    settle_batch_members_with_db ?issue db ~execution_id:operation_id
  in
  function
  | Reducer.Cancel_queued { completed_at } ->
    write
      "UPDATE operations SET state = 'cancelled', input_json = NULL, completed_at = ? WHERE operation_id = ? AND state = 'queued'"
      (fun stmt ->
        let* () = bind_float db stmt ~operation:"bind cancellation time" 1 completed_at in
        bind_text db stmt ~operation:"bind cancelled operation" 2 (Id.to_string operation_id))
  | Reducer.Succeed_running { completed_at; outcome_ref } ->
    write
      "UPDATE operations SET state = 'succeeded', input_json = NULL, completed_at = ?, outcome_ref = ? WHERE operation_id = ? AND state = 'running'"
      (fun stmt ->
        let* () = bind_float db stmt ~operation:"bind success time" 1 completed_at in
        let* () = bind_text db stmt ~operation:"bind outcome reference" 2 outcome_ref in
        bind_text db stmt ~operation:"bind succeeded operation" 3 (Id.to_string operation_id))
  | Reducer.Fail_running { completed_at; failure = { kind; detail; outcome_ref; issue } } ->
    let set_issue = match issue with None -> "" | Some _ -> ", failure_issue = ?6" in
    write ?issue
      ("UPDATE operations SET state = 'failed', input_json = NULL, completed_at = ?1, \
        outcome_ref = ?2, failure_kind = ?3, failure_detail = ?4"
       ^ set_issue ^ " WHERE operation_id = ?5 AND state = 'running'")
      (fun stmt ->
        let* () = bind_float db stmt ~operation:"bind failure time" 1 completed_at in
        let* () = bind_optional_text db stmt ~operation:"bind failure outcome" 2 outcome_ref in
        let* () = bind_text db stmt ~operation:"bind failure kind" 3 (Operation.failure_kind_to_string kind) in
        let* () = bind_text db stmt ~operation:"bind failure detail" 4 detail in
        let* () = bind_text db stmt ~operation:"bind failed operation" 5 (Id.to_string operation_id) in
        match issue with
        | None -> Ok ()
        | Some issue -> bind_text db stmt ~operation:"bind failure issue" 6 (Connector_notice.to_wire issue))
  | Reducer.Start _ | Requeue_continuation | Edit_queued _ | Move_queued _ ->
    Error (Keeper_chat_operation_store.Integrity_error "nonterminal command cannot settle an operation")
;;

let persist_terminal ?(answered = Answered) store ~operation_id make_command =
  Keeper_chat_operation_store.persist_and_readback store (fun () ->
    let* current = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db current in
    let command = make_command (Keeper_chat_native_call.native_call_of_execution execution) in
    let* expected =
      Reducer.apply current command |> Result.map_error (Keeper_chat_operation_store.reducer_error operation_id)
    in
    let* () = settle_direct_semantic store execution ~answered command in
    let* () = write_terminal_with_db store.Keeper_chat_operation_store.db ~operation_id command in
    Ok expected)
;;

let cancel_queued store ~now ~operation_id =
  persist_terminal store ~operation_id (fun _ -> Reducer.Cancel_queued { completed_at = now })
;;

let succeed_running store ~now ~operation_id ~outcome_ref =
  persist_terminal store ~operation_id (fun _ ->
    Reducer.Succeed_running { completed_at = now; outcome_ref })
;;

let hand_over_running store ~now ~operation_id ~outcome_ref =
  persist_terminal ~answered:Handed_over store ~operation_id (fun _ ->
    Reducer.Succeed_running { completed_at = now; outcome_ref })
;;

let fail_running ?issue store ~now ~operation_id ~kind ~detail ~outcome_ref =
  persist_terminal store ~operation_id (fun native_call ->
    failure_command ~now native_call { kind; detail; outcome_ref; issue })
;;

let reconcile_semantic_running store ~now =
  let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
  List.fold_left (fun result (execution : Semantic.t) ->
    let* count = result in
    match execution.native_call, execution.phase with
    | (Keeper_native_call.Active _ | Keeper_native_call.Goes_on _), _ -> Ok count
    | (Keeper_native_call.No_native_call | Keeper_native_call.Terminal_unacknowledged _),
      (Semantic.Running | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _) ->
        let* next = Semantic.apply ~now
          (Semantic.Require_reconciliation "process restarted during semantic execution") execution
          |> Result.map_error (fun error -> Keeper_chat_operation_store.Integrity_error (Semantic.error_to_string error)) in
        let* () = Keeper_chat_execution_record.update_semantic store ~expected:execution next in
        Ok (count + 1)
    | (Keeper_native_call.No_native_call | Keeper_native_call.Terminal_unacknowledged _),
      (Semantic.Preparing | Semantic.Ready | Semantic.Preparing_checkpoint _ | Semantic.Preparation_wait _ | Semantic.Suspended _
      | Semantic.Recovering _ | Semantic.Settled _) -> Ok count) (Ok 0) executions
;;

type running_settlement =
  | After_process_restart
  | After_store_recovery

(* What a settled row says happened. Both causes end the same way -- no live
   executor will commit this row -- and differ only in what took it away. *)
let running_settlement_failure = function
  | After_process_restart ->
    Operation.Interrupted_by_restart, "process restarted before terminal operation commit"
  | After_store_recovery ->
    ( Operation.Store_unavailable
    , "the operation store became unavailable before terminal operation commit" )
;;

let running_settlement_unacknowledged_detail = function
  | After_process_restart -> "process restarted before Owner receipt acknowledgement"
  | After_store_recovery ->
    "the operation store became unavailable before Owner receipt acknowledgement"
;;

type restart_native_call =
  { snapshot_store : Keeper_chat_operation_store.t
  ; operation : Operation.t
  ; execution_revision : int64
  ; call : Keeper_native_call.t
  }

let running_operations_with_db db =
  with_statement db ~operation:"read interrupted direct operations"
    ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE state = 'running'")
    (fun statement ->
      let rec read acc =
        let rc = Sqlite3.step statement in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
        else if rc = Sqlite3.Rc.ROW then
          let* operation = Rows.operation statement in read (operation :: acc)
        else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db "read interrupted direct operations" rc)) in
      read [])

let running_native_calls store =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* running = running_operations_with_db store.Keeper_chat_operation_store.db in
  let* calls = List.fold_left (fun result (operation : Operation.t) ->
    let* calls = result in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
    match execution with
    | Some ({ native_call = Keeper_native_call.Active call; revision; _ } : Semantic.t) ->
      Ok ({ snapshot_store = store; operation; execution_revision = revision; call } :: calls)
    | Some { native_call = Keeper_native_call.No_native_call | Goes_on _ | Terminal_unacknowledged _; _ }
    | None -> Ok calls) (Ok []) running in
  Ok (List.rev calls)

(* An Active call lives only on an unsettled execution: a terminal transition
   refuses one with [Native_call_unsettled]. The operation holding it is
   Running, or Queued once a restart settlement has requeued it. *)
let active_native_calls store =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* executions = Keeper_chat_operation_store.owning_semantic_rows store.Keeper_chat_operation_store.db in
  Ok (List.filter_map (fun (execution : Semantic.t) ->
    match execution.native_call with
    | Keeper_native_call.Active call -> Some call
    | Keeper_native_call.No_native_call | Keeper_native_call.Goes_on _
    | Keeper_native_call.Terminal_unacknowledged _ -> None)
    executions)

(* Journal I/O happens before this transaction, in the Owner's Eio mailbox.
   Missing observations deliberately leave Active calls Running until the
   application runtime is ready. Supplied observations must still name the
   same Store handle, complete operation, semantic revision and native call. *)
let settle_running_without_executor_with_journal_terminal
    ~observations store ~cause ~now =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () =
    Operation.validate_timestamp ~field:"completed_at" now
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* running = running_operations_with_db store.Keeper_chat_operation_store.db in
    let* _validated = List.fold_left (fun result ((observed : restart_native_call), _) ->
      let* seen = result in
      let id = observed.operation.operation_id in
      let* () =
        if observed.snapshot_store == store
           && not (List.exists (Operation.Operation_id.equal id) seen)
        then Ok ()
        else Error (Keeper_chat_operation_store.Integrity_error "restart journal observation has another Store or duplicate operation") in
      let* operation = match List.find_opt
          (fun (operation : Operation.t) -> Operation.Operation_id.equal operation.operation_id id) running with
        | Some operation when operation = observed.operation -> Ok operation
        | Some _ | None -> Error (Keeper_chat_operation_store.Integrity_error "restart journal operation changed after observation") in
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* () = match execution with
        | Some ({ native_call = Keeper_native_call.Active call; revision; _ } : Semantic.t)
          when Int64.equal revision observed.execution_revision
               && Keeper_native_call.equal call observed.call -> Ok ()
        | Some
            { native_call =
                (Keeper_native_call.Active _ | No_native_call | Goes_on _ | Terminal_unacknowledged _)
            ; _
            }
        | None -> Error (Keeper_chat_operation_store.Integrity_error "restart journal native call changed after observation") in
      Ok (id :: seen)) (Ok []) observations in
    (* A running operation with a durable continuation goes back to Queued and
       resumes, and so does one a restart cut before its dispatch: its record
       still says [Ready], or whose call it goes on from in a new one. Any other
       is a request whose executor ended without
       committing it, and only those are failed below. An active native call
       resumes only after a restart whose journal read found no terminal.
       After store recovery this process is the one that ran the call, and the
       commit the outage refused may be the Owner closing it, so it is closed
       as an unknown effect, not run again. *)
    let kind, detail = running_settlement_failure cause in
    let failure : Operation.failure = { kind; detail; outcome_ref = None; issue = None } in
    let* interrupted = List.fold_left (fun result (operation : Operation.t) ->
      let* interrupted = result in
      let interrupt native_call =
        Ok ((operation, failure_command ~now native_call failure) :: interrupted)
      in
      let requeue_cut_call expected =
        Keeper_chat_execution_record.requeue_cut_call_with_db store ~now operation ~expected
        |> Result.map (fun (_ : Operation.t) -> interrupted)
      in
      (* Nobody was told of the call's end: that takes the operation's own
         terminal, and it is still Running. *)
      let go_on (call : Keeper_native_call.t) =
        let* expected =
          Keeper_chat_native_call.apply_direct_native_call_with_db store ~now
            ~operation_id:operation.operation_id ~execution_digest:operation.execution_digest
            (Keeper_native_call.Go_on { call_id = call.call_id })
        in
        requeue_cut_call expected
      in
      let fail_call expected ~detail =
        let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Settle (Semantic.Failed detail)) expected in
        let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
        interrupt next.native_call
      in
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      match execution with
      | Some ({ Semantic.native_call = Keeper_native_call.Active call; _ } as expected) ->
        (* Record the call's terminal first, then settle. Settling an active
           receipt directly is refused with [Native_call_unsettled]: the
           receipt must name its disposition before the semantic layer accepts
           a terminal transition. *)
        let close_and_fail ~disposition ~detail =
          let* closed =
            Keeper_chat_native_call.apply_direct_native_call_with_db store ~now ~operation_id:operation.operation_id
              ~execution_digest:operation.execution_digest
              (Keeper_native_call.Terminal
                 { call_id = call.Keeper_native_call.call_id
                 ; disposition
                 })
          in
          fail_call closed ~detail
        in
        (match cause with
         | After_process_restart ->
           (match List.find_opt (fun ((observed : restart_native_call), _) ->
              Operation.Operation_id.equal observed.operation.operation_id operation.operation_id) observations with
            | None -> Ok interrupted
            | Some (_, Ok (Some disposition)) when Keeper_native_call.result_recorded disposition ->
              requeue_cut_call expected
            | Some (_, Ok (Some disposition))
              when Keeper_native_call.failed_with_known_effects disposition -> go_on call
            | Some (_, Ok (Some disposition)) ->
              (* The Owner gate reports a journal terminal for this still-active
                 receipt. Re-queueing would end in a bare string error on the
                 next dispatch instead of one interrupted settlement the
                 requester can read. *)
              close_and_fail ~disposition
                ~detail:(running_settlement_unacknowledged_detail cause)
            | Some (_, Ok None) -> requeue_cut_call expected
            | Some (_, Error _) ->
              (* Nothing read whether the call ended or what it did, so it is
                 not run again. Requeued, a claim that cannot read the journal
                 either would leave the row Running with the call Active, and
                 this Keeper would claim nothing else until the next restart. *)
              close_and_fail ~disposition:Keeper_native_call.unknown_effect_disposition
                ~detail:"the restart could not read the native call's journal; its effect is unknown")
         | After_store_recovery ->
           close_and_fail ~disposition:Keeper_native_call.unknown_effect_disposition
             ~detail:"the operation store became unavailable while its native call was active; \
                      its effect is unknown")
      | Some ({ Semantic.native_call = Keeper_native_call.Goes_on _; _ } as expected) ->
        (match cause with
         | After_process_restart -> requeue_cut_call expected
         | After_store_recovery -> fail_call expected ~detail)
      | Some ({ Semantic.native_call = Keeper_native_call.Terminal_unacknowledged (call, disposition); _ } as expected) ->
        (* A committed Core terminal is not an Owner response receipt. The
           result of a call that succeeded is still in its journal, so the call
           opens again and waits for its journal read like any other. *)
        (match cause with
         | After_process_restart
           when Keeper_native_call.result_recorded disposition
                && Semantic.holds_slot expected.phase ->
           Keeper_chat_native_call.apply_direct_native_call_with_db store ~now
             ~operation_id:operation.operation_id ~execution_digest:operation.execution_digest
             (Keeper_native_call.Reopen { call_id = call.Keeper_native_call.call_id })
           |> Result.map (fun (_ : Semantic.t) -> interrupted)
         | After_process_restart
           when Keeper_native_call.failed_with_known_effects disposition
                && Semantic.holds_slot expected.phase -> go_on call
         | After_process_restart | After_store_recovery ->
           fail_call expected ~detail:(running_settlement_unacknowledged_detail cause))
      | None | Some { Semantic.native_call = Keeper_native_call.No_native_call; _ } ->
        (match Keeper_chat_execution_record.undispatched execution, cause with
         | Some _, After_process_restart ->
           Keeper_chat_execution_record.undo_claim_with_db store.Keeper_chat_operation_store.db operation |> Result.map (fun () -> interrupted)
         | Some expected, After_store_recovery ->
           (* The child ran in this process and its settlement is what the
              outage refused. That could be an operator's interrupt. *)
           fail_call expected ~detail
         | None, (After_process_restart | After_store_recovery) ->
           let* blocked = Keeper_chat_preparation_wait.block_preparing_with_db store ~now
               ~detail:"official checkpoint preparation interrupted before dispatch admission" operation execution in
           (match blocked with
            | Some _ -> Ok interrupted
            | None ->
              (* A claimed restart has not begun yet: its row is still
                 [Recovering Input_restart], so a process that died between the
                 claim and [begin_direct_input_restart] puts it back in the queue
                 instead of failing the operation under a live restart row. *)
              if Receipt_wait_state.requeue_on_restart ~now execution
              then Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation |> Result.map (fun _ -> interrupted)
              else interrupt Keeper_native_call.No_native_call))) (Ok []) running in
    let interrupted = List.rev interrupted in
    let* _reconciled = reconcile_semantic_running store ~now in
    let* () = List.fold_left (fun result ((operation : Operation.t), command) ->
      let* () = result in
      write_terminal_with_db store.Keeper_chat_operation_store.db ~operation_id:operation.operation_id command)
      (Ok ()) interrupted in
    (* The failed rows as they were read, still [Running]: the caller needs
       their identity and source to leave an operator-visible failure row,
       which the store cannot write itself. *)
    (match cause with
     | After_process_restart -> ()
     | After_store_recovery ->
       Option.iter Transaction.fail_next_commit (Atomic.exchange Keeper_chat_operation_store.next_recovery_commit_fault None));
    Ok (List.map fst interrupted))
;;

let settle_running_without_executor store ~cause ~now =
  let* observations = match cause with
    | After_store_recovery -> Ok []
    | After_process_restart ->
      let* calls = running_native_calls store in
      Ok (List.map (fun call -> call, Ok None) calls) in
  settle_running_without_executor_with_journal_terminal
    ~observations store ~cause ~now
;;
