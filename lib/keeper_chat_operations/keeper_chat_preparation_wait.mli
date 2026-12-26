(** An operation whose client could not be prepared, and the retry a person allows for it. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

(** A durable preparation failure blocks this operation until an operator retries
    the exact observed revision and original input digest. It is not a timer. *)
type preparation_wait_observation = private
  { revision : int64; execution_digest : string; waiting : Semantic.preparation_wait }

val direct_preparation_wait : Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (preparation_wait_observation option, Keeper_chat_operation_store.error) result

val wait_direct_preparation : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> observed:Semantic.gate_checkpoint -> detail:string -> (Operation.t, Keeper_chat_operation_store.error) result

(** A lost commit acknowledgement succeeds only after the exact queued operation
    and expected semantic transition are read back. A rolled-back retry keeps
    the original wait blocked. [Store_unavailable] does not prove rollback when
    confirmation also fails: a committed explicit retry already authorizes
    normal admission of the same operation after storage recovery. Read the
    operation and its preparation wait before deciding whether to retry. *)
val retry_direct_preparation : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  expected_revision:int64 -> execution_digest:string -> (Operation.t, Keeper_chat_operation_store.error) result

(** Commit before any official-client account/session/transport entry. It moves
    a claimed request and a prepared client checkpoint to Running, so a row
    that still says [Ready] never reached a client. Committing it again for an
    execution that began changes nothing. An uncertain write is Error even if
    its transaction committed. *)
val enter_direct_preparation : Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> (unit,Keeper_chat_operation_store.error) result

val block_preparing_operations : Keeper_chat_operation_store.t -> now:float -> (unit,Keeper_chat_operation_store.error) result

val block_preparing_with_db : Keeper_chat_operation_store.t -> now:float -> detail:string -> Operation.t -> Semantic.t option -> (Keeper_chat_operation_reducer.Operation.t option, Keeper_chat_operation_store.error) result
