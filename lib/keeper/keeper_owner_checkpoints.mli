(** Input checkpoints, history clears and native calls, written on behalf of the
    running child. A child captures a writer first; each write checks that the
    same child still runs on the same trace. *)

val current_input :
  Keeper_owner_actor.t -> (Keeper_owner_command.current_input_checkpoint, Keeper_owner_error.error) result

val begin_input :
  Keeper_owner_actor.t -> Keeper_id.Trace_id.t -> Keeper_interrupt_token.t ->
  (Keeper_owner_command.input_checkpoint_writer, Keeper_owner_error.error) result

val advance_input :
  Keeper_owner_actor.t -> Keeper_owner_command.input_checkpoint_writer ->
  Keeper_owner_command.input_checkpoint_change ->
  (Keeper_owner_command.input_checkpoint_writer, Keeper_owner_error.error) result

val bind_retired_input_cut :
  Keeper_owner_actor.t -> Keeper_owner_command.input_checkpoint_writer ->
  Keeper_owner_command.retired_input_cut ->
  (Keeper_owner_command.input_checkpoint_writer, Keeper_owner_error.error) result

val begin_history_clear :
  Keeper_owner_actor.t -> Keeper_interrupt_token.t ->
  (Keeper_owner_command.history_clear_writer, Keeper_owner_error.error) result

val commit_history_clear :
  Keeper_owner_actor.t -> Keeper_owner_command.history_clear_writer -> Keeper_history_clear.receipt ->
  (unit, Keeper_owner_error.error) result

val native_call_writer : Keeper_owner_actor.t -> string -> Keeper_owner_command.native_call_writer

val update_native_call :
  Keeper_owner_actor.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string ->
  Keeper_native_call.change ->
  (unit, Keeper_owner_error.error) result

val record_answer_send :
  Keeper_owner_actor.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  Keeper_answer_send.change ->
  (unit, Keeper_owner_error.error) result
(** A stopping Owner refuses [Begin], so the next process sends the answer, and
    still records [Confirm] for a send that is already out. *)
