(** An operation that waits on a saved checkpoint, and its return to the queue when the wait ends. *)

module Operation = Keeper_chat_operation

(** Durable cooperative checkpoint continuation, independent of provider retry. *)
val direct_checkpoint : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t -> (Keeper_semantic_execution.gate_checkpoint option, Keeper_chat_operation_store.error) result

val defer_direct_checkpoint : ?receipt_waits:Keeper_semantic_execution.receipt_obligation list -> Keeper_chat_operation_store.t -> now:float ->
  operation_id:Operation.Operation_id.t -> execution_digest:Agent_core_sha256.t ->
  checkpoint:Keeper_semantic_execution.gate_checkpoint -> (Operation.t, Keeper_chat_operation_store.error) result
(** With [receipt_waits], the same transaction first adds each of those requests
    to the execution (Await_receipt) and then ends the turn, so the turn waits
    for all of them. A request another active execution owns is
    [Invalid_input] and nothing changes, so the turn continues. A repeated call
    after an uncertain commit confirms only when the execution holds every
    request. Without them the call is the plain cooperative yield. *)

val resume_direct_checkpoint : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  observed:Keeper_semantic_execution.gate_checkpoint -> (unit, Keeper_chat_operation_store.error) result
