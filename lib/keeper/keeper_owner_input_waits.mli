(** A turn that asks for input: the running chat child defers its operation to
    the wait, and a maintenance child later answers it in three steps. *)

val defer :
  Keeper_owner_actor.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  child:Keeper_interrupt_token.t ->
  request:Agent_core.Agent_input_request.t ->
  (Keeper_chat_operation.t, Keeper_owner_error.error) result

val begin_response :
  Keeper_owner_actor.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  observed:Keeper_semantic_execution.input_wait ->
  child:Keeper_interrupt_token.t ->
  (Keeper_owner_command.input_response_writer, Keeper_owner_error.error) result

val prepare_response :
  Keeper_owner_actor.t -> Keeper_owner_command.input_response_writer ->
  Keeper_input_wait_response.plan -> (unit, Keeper_owner_error.error) result

val commit_response :
  Keeper_owner_actor.t -> Keeper_owner_command.input_response_writer ->
  Keeper_input_wait_response.receipt -> (unit, Keeper_owner_error.error) result
