(** An operation that waits at a Gate: its approval, the obligations it leaves, and its reconciliation. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

val direct_gate_state : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_wait_state option, Keeper_chat_operation_store.error) result

val direct_gate_obligations : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_obligation list, Keeper_chat_operation_store.error) result

val direct_gate_told : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_obligation option, Keeper_chat_operation_store.error) result
(** The one approval request that the operation went on from, while it still
    owes it: the decision is in the operation's history, and an approved call
    can still be made. A run that goes on takes it along: on another runtime,
    from a checkpoint, or with the native call that a server stop cut. *)

val defer_direct_gate : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:Agent_core_sha256.t ->
  waiting:Semantic.gate_wait -> (Operation.t, Keeper_chat_operation_store.error) result

val resolve_direct_gate : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  resolution:Semantic.gate_resolution -> (Operation.t, Keeper_chat_operation_store.error) result

val resume_direct_gate : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  waiting:Semantic.gate_wait -> resolution:Semantic.gate_resolution -> (unit, Keeper_chat_operation_store.error) result

val discharge_direct_gate : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  obligation:Semantic.gate_obligation -> (unit, Keeper_chat_operation_store.error) result

val direct_gate_waits : Keeper_chat_operation_store.t -> ((Operation.Operation_id.t * Semantic.gate_wait_state) list, Keeper_chat_operation_store.error) result

val defer_direct_gate_reconciliation : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:Agent_core_sha256.t ->
  binding:Semantic.gate_binding -> diagnostic:string -> (Operation.t, Keeper_chat_operation_store.error) result

val direct_gate_binding : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_binding option, Keeper_chat_operation_store.error) result

val direct_gate_bindings : Keeper_chat_operation_store.t -> ((Operation.Operation_id.t * Semantic.gate_binding) list, Keeper_chat_operation_store.error) result

val reconcile_direct_gate_binding : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  binding:Semantic.gate_binding -> waiting:Semantic.gate_wait -> (unit, Keeper_chat_operation_store.error) result
