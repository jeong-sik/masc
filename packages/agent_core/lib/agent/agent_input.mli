(** Private user-input normalization for Agent run entry points. *)

val base_messages : Agent_types.t -> Types.message list
val trace_prompt_of_blocks : Types.content_block list -> string

val validate_user_input_blocks
  :  Types.content_block list
  -> (unit, Error.t) result

val validate_user_input_metadata : Types.metadata -> (unit, Error.t) result

val prepare :
  Agent_types.t -> metadata:Types.metadata ->
  execution_store:Agent_execution_runner.store option -> Types.content_block list ->
  (Types.content_block list * Agent_execution_runner.store option, Error.t) result

val verify_continuation :
  Agent_types.t -> Agent_execution_runner.store option -> (unit, Error.t) result
