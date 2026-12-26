(** Tool results between the server, which runs the tool, and the Keeper
    process that asked. *)

val projection_to_wire : Tool_output.model_projection -> Keeper_process_wire.result_projection
val projection_of_wire : Keeper_process_wire.result_projection -> Tool_output.model_projection
val result_to_wire : Tool_result.result -> Keeper_process_wire.tool_result

val result_of_answer
  :  tool_name:string
  -> Keeper_process_wire.call_answer
  -> Tool_result.result
(** What the Keeper's turn gets. A call whose end the server does not know
    fails with {!Failure_effect.Effect_outcome_unknown}, so the model is told
    to look before it asks again. *)
