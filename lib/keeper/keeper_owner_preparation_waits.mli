(** A turn whose official client could not be prepared: admission before the
    dispatch, the wait after a failed preparation, and an operator's retry. *)

module Operation_id = Keeper_chat_operation.Operation_id

val enter :
  Keeper_owner_actor.t -> operation_id:Operation_id.t -> execution_digest:string ->
  child:Keeper_interrupt_token.t -> (unit, Keeper_owner_error.error) result

val wait :
  Keeper_owner_actor.t ->
  operation_id:Operation_id.t ->
  execution_digest:string ->
  observed:Keeper_semantic_execution.gate_checkpoint ->
  failure:Agent_core.Error.t ->
  child:Keeper_interrupt_token.t ->
  (Keeper_chat_operation.t, Keeper_owner_error.error) result

val retry :
  Keeper_owner_actor.t -> operation_id:Operation_id.t -> expected_revision:int64 ->
  execution_digest:string -> (Keeper_chat_operation.t, Keeper_owner_error.error) result
