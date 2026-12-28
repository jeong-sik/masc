(** How an operation ends: success, failure, cancellation, and the Running rows a restart or an outage left behind. *)

module Operation = Keeper_chat_operation

val cancel_queued
  :  Keeper_chat_operation_store.t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> (Operation.t, Keeper_chat_operation_store.error) result
(** Cancel a [Queued] operation and settle its execution in one transaction.
    An operation a restart settlement requeued still holds its Active native
    call, and no executor holds that call. The cancel closes it with
    {!Keeper_native_call.unknown_effect_disposition} and the settled execution
    keeps that receipt. *)

val succeed_running
  :  Keeper_chat_operation_store.t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> outcome_ref:string
  -> (Operation.t, Keeper_chat_operation_store.error) result

val hand_over_running
  :  Keeper_chat_operation_store.t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> outcome_ref:string
  -> (Operation.t, Keeper_chat_operation_store.error) result
(** {!succeed_running} for a request whose decision goes to the Keeper's next
    turn. The operation is [Succeeded], because nothing failed and nobody has
    to act on it. Its execution ends as {!Keeper_semantic_execution.Handed_over}
    and still names the approval, so the intake of the next turn finds the
    decision. Refused when the execution owes no approval. *)

val fail_running
  :  ?issue:Connector_laws.issue
  -> Keeper_chat_operation_store.t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> kind:Operation.failure_kind
  -> detail:string
  -> outcome_ref:string option
  -> (Operation.t, Keeper_chat_operation_store.error) result
(** Commit the failure and its issue for this operation and every batch
    member. The transaction reads the native receipt. An unknown effect
    requires [Check_effect] unless [issue] already proves [Already_done].
    Otherwise the supplied issue is preserved, including [None].
    In a v3 store without the issue column, the first classified failure adds
    that column in the same transaction. Older binaries validate the original
    table definition exactly and will refuse the extended store. *)

(** What left [Running] rows without a live executor. *)
type running_settlement =
  | After_process_restart
      (** Boot: no executor survives a restart. The end of the process ended the
          run and not the request, so the row goes back to [Queued] where it
          stood; one that cannot run again fails as [Interrupted_by_restart]. *)
  | After_store_recovery
      (** The store was reopened by the same process after an outage, with no
          chat child in flight. The child's terminal commit was lost to the
          outage, so rows without a stored wait fail as [Store_unavailable].
          This process ran any call still active, and the lost commit may be
          the Owner closing it, so that call is closed with
          {!Keeper_native_call.unknown_effect_disposition} instead of resumed. *)

val running_settlement_failure : running_settlement -> Operation.failure_kind * string
(** The kind and detail of a row that a settlement fails. *)

(** Settle every [Running] operation that has no executor, as
    {!Keeper_receipt_wait_state.lost_run} says. A request that runs again needs
    the one place its answer has in the conversation, so the caller first ends
    an operation for which something is already there. Returns
    the failed operations as they were read, so the caller can leave an
    operator-visible failure row for each: without one, a request cut off this
    way vanished from the transcript with no answer (msx-retro-mania, three
    requests on 2026-09-14). *)
val settle_running_without_executor :
  Keeper_chat_operation_store.t -> cause:running_settlement -> now:float -> (Operation.t list, Keeper_chat_operation_store.error) result

type restart_native_call = private
  { snapshot_store : Keeper_chat_operation_store.t
  ; operation : Operation.t
  ; execution_revision : int64
  ; call : Keeper_native_call.t
  }

val running_native_calls : Keeper_chat_operation_store.t -> (restart_native_call list, Keeper_chat_operation_store.error) result
(** Exact Running operations with Active native calls. The Owner reads these
    before journal I/O; they grant no dispatch authority. *)

val active_native_calls : Keeper_chat_operation_store.t -> (Keeper_native_call.t list, Keeper_chat_operation_store.error) result
(** The Active native call of every unsettled execution, whether its operation
    is Running or a restart settlement put it back in the queue. The Owner
    reads these when it starts, before it claims anything; they grant no
    dispatch authority. *)

val settle_running_without_executor_with_journal_terminal :
  observations:(restart_native_call *
    (Agent_core.Agent.execution_terminal_disposition option, string) result) list ->
  Keeper_chat_operation_store.t -> cause:running_settlement -> now:float -> (Operation.t list, Keeper_chat_operation_store.error) result
(** Restart settlement from previously read journal observations. No callback
    or journal I/O runs in its transaction. An Active call without an
    observation remains Running, outside the interrupted result and batch
    settlement. A supplied observation must still match the exact operation,
    execution revision and native call or the transaction refuses unchanged.
    Some terminal records the disposition. A retired call that nobody
    cancelled is acknowledged, and the operation starts again from its input;
    any other fails it as Interrupted_by_restart.
    None puts the operation back in the queue with its call still Active. A
    journal read Error closes the call with
    {!Keeper_native_call.unknown_effect_disposition} and fails the operation
    as Interrupted_by_restart: nothing read whether the call ended or what it
    did, so it is not run again. After_store_recovery retains its
    unknown-effect policy. A new or previously recorded unknown-effect
    receipt commits [Check_effect] with the failure of the whole batch.
    A retired or absent call leaves the interruption unclassified.
    The ungated wrapper above keeps its original immediate requeue contract. *)
