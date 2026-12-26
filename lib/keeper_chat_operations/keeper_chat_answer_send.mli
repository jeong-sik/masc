(** The send of an operation's answer, in the operation's own record. *)

module Operation = Keeper_chat_operation

val state :
  Keeper_chat_operation_store.t -> operation_id:Operation.Operation_id.t ->
  (Keeper_answer_send.t, Keeper_chat_operation_store.error) result

val record :
  Keeper_chat_operation_store.t -> now:float -> operation_id:Operation.Operation_id.t ->
  Keeper_answer_send.change -> (unit, Keeper_chat_operation_store.error) result
(** [Ok] once the change is on disk. An operation that is Queued, or was
    cancelled there, gave its turn up for a wait, so what its channel gets now
    is the wait's own line: there is nothing to record. A second [Begin] is
    [Invalid_input]. *)
