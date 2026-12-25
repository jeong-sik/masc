(** An operation that waits for a person's answer, and the response that lets it go on. *)

module Operation = Keeper_chat_operation

val direct_input_wait : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_wait option, Keeper_chat_operation_store.error) result

val defer_direct_input_wait : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:Agent_core_sha256.t -> waiting:Keeper_semantic_execution.input_wait -> (Operation.t, Keeper_chat_operation_store.error) result
(** Atomic original direct-operation input wait. The Owner must first validate
    its original child, trace and exact retained request. The transaction checks
    current input ownership, the execution digest and matching native Retire;
    it acknowledges that receipt, records the wait and requeues the same input.
    Active/unknown effects, stale references and conflicting waits are refused.
    Waiting is blocked from claiming and priority indefinitely; no time-based
    expiry or generic resume. An uncertain commit stays Error; read actual
    state before reconciliation. This grants no response admission. *)

val direct_input_response_intent : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_response_intent option, Keeper_chat_operation_store.error) result
(** The actual persisted intent, or None when no intent is recorded. Files or
    matching checkpoint hashes never supply a missing intent. *)

val direct_input_branch : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_branch option, Keeper_chat_operation_store.error) result
(** Read this exact operation's stored branch, never the trace's global head. *)

val prepare_direct_input_response : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:Agent_core_sha256.t -> intent:Keeper_semantic_execution.input_response_intent ->
  (unit, Keeper_chat_operation_store.error) result
(** Record one response intent under the original queued operation/digest/wait,
    acknowledged native state and current input predecessor in one transaction.
    The Owner must first validate its original child, canonical source and frozen
    candidate and confirm candidate retention. This primitive does no checkpoint filesystem I/O
    and grants no response acceptance or resume. Source/candidate join semantic
    retention; duplicates preserve the fact, conflicting intents refuse. A
    same-payload canonical intent can advance only to Operation_input. That
    destination preserves the global input and the exact current branch wait;
    Canonical_input still requires the original global predecessor. Commit
    uncertainty stays Error without readback-to-success or cleanup authority. *)

val resolve_direct_input_wait : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:Agent_core_sha256.t -> installed:Keeper_semantic_execution.input_response_intent ->
  (unit, Keeper_chat_operation_store.error) result
(** The Owner first validates its exclusive response child and sealed physical
    installation receipt. One transaction consumes the exact queued wait and
    current input predecessor, publishes its consumed checkpoint and enables the
    same operation's checkpoint continuation. This is never a new prompt.
    The transaction requires the exact prepared intent from the receipt,
    including its destination. Operation_input consumes its candidate into the
    operation's branch without updating the trace's global input. Duplicate/stale
    responses refuse; uncertain commit acknowledgement stays
    Error and grants no retry or retained-file deletion authority. *)
