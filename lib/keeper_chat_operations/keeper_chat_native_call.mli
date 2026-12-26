(** The native call an operation has open, and the input checkpoint recorded with it. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

val direct_native_call : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Keeper_native_call.state, Keeper_chat_operation_store.error) result

val goes_on_after_restart : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (bool, Keeper_chat_operation_store.error) result
(** The next process can go on with the operation without an Active call:
    nothing was sent for it yet ({!Keeper_chat_execution_record.undispatched}),
    its call ended with a result nobody used
    ({!Keeper_native_call.result_recorded}), or it goes on in a new call
    ([Goes_on], {!Keeper_native_call.failed_with_known_effects}). *)

val update_direct_native_call : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> Keeper_native_call.change -> (unit, Keeper_chat_operation_store.error) result
(** Owner-serialized native-call identity and checkpoint CAS. Every change
    verifies the current direct-operation execution digest. *)

val update_direct_input_checkpoint : ?allow_turn_reset:bool -> Keeper_chat_operation_store.t -> now:float ->
  operation_id:Operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t ->
  observed_input:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t ->
  (Keeper_chat_input_checkpoint.input_checkpoint_update, Keeper_chat_operation_store.error) result
(** Atomically advance the active direct native call and the trace's input
    owner. A stale input predecessor leaves both unchanged. The native-call
    identity, operation digest and phase retain their existing validation.
    An uncertain commit remains Error even if it installed both references.
    Reread native and input ownership together before reconciling; semantic
    readback alone is not confirmation and blind retry is not permitted. *)

val bind_direct_input_checkpoint : Keeper_chat_operation_store.t -> now:float ->
  operation_id:Operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t ->
  observed_input:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t ->
  (Keeper_chat_input_checkpoint.input_checkpoint_update, Keeper_chat_operation_store.error) result
(** Atomically bind the next native call and publish a verified input history
    cut. Owner validates the transformation before using this storage primitive.
    Both predecessor comparisons are transactional; uncertain commits stay Error. *)

val native_call_of_execution : Semantic.t option -> Keeper_native_call.state

val apply_direct_native_call_with_db : Keeper_chat_operation_store.t -> now:float -> operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string -> Keeper_native_call.change -> (Semantic.t, Keeper_chat_sqlite.Store_error.t) result
