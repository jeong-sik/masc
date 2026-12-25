(** An operation that waits to run again: a cooling runtime retry, or a restart from its admitted input. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

val direct_input_restart : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, Keeper_chat_operation_store.error) result
(** The restart a stalled operation waits on, or [None] when it waits on none. *)

val direct_runtime_retry :
  Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Semantic.runtime_retry option, Keeper_chat_operation_store.error) result
(** A pending continuation is bound to the same operation's current canonical
    input digest. Terminal, edited or mismatched input cannot authorize replay. *)

val defer_direct_runtime_retry :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:Agent_core_sha256.t ->
  continuation:Semantic.runtime_retry -> (Operation.t, Keeper_chat_operation_store.error) result
(** Atomically preserve the original operation input and frozen checkpoint/runtime
    authority in the existing semantic journal, and return the same operation to
    Queued. The caller must already have persisted the canonical checkpoint. *)

(** Apply one Owner observation of all live retries. Return the ids
    whose exact witnesses matched. Place their releases and elapsed
    timers in previous queue order within the same transaction. *)
val update_direct_runtime_retry_waits :
  Keeper_chat_operation_store.t -> now:float ->
  (Operation.Operation_id.t * Semantic.runtime_retry * Semantic.runtime_retry) list ->
  (Operation.Operation_id.t list, Keeper_chat_operation_store.error) result

val update_direct_runtime_retry_wait :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  observed:Semantic.runtime_retry -> replacement:Semantic.runtime_retry -> (bool, Keeper_chat_operation_store.error) result
(** Update only the exactly observed queued retry after a dependency change. The retained checkpoint,
    operation input and effect scope stay owned by the same execution. Returns
    [false] when another transition has replaced or consumed the witness. *)

val defer_direct_input_restart :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:Agent_core_sha256.t ->
  restart:Semantic.input_restart -> (Operation.t, Keeper_chat_operation_store.error) result
(** Return a running direct operation whose turn stalled before it saved any
    tool result to the queue, holding its admitted input, the run count and the
    earliest start. It resumes nothing: the next run begins from the input.
    Refused while a Gate obligation, an input branch or an unsettled native
    call exists, so a decision or an unknown effect is never dropped. An
    uncertain commit is read back before it is reported. *)

val begin_direct_input_restart :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  (Semantic.input_restart option, Keeper_chat_operation_store.error) result
(** For the running operation a claim just took: [Some restart] when it was
    deferred by {!defer_direct_input_restart}, and its execution is [Running]
    again; [None] when it carries no restart. *)

val resume_direct_runtime_retry :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  observed:Semantic.runtime_retry -> (unit, Keeper_chat_operation_store.error) result
(** The caller independently re-reads and validates the canonical checkpoint.
    After Owner claim, compare that observed checkpoint/runtime identity before
    consuming continuation into Running. An interrupted resumed execution needs
    reconciliation; it is never blindly replayed from a stale checkpoint. *)
