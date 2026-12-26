(** Agent board tool runtime — post, reply, vote, list, get. *)

val handle_board_tool :
  meta:Keeper_meta_contract.keeper_meta ->
  result_projection:Tool_output.model_projection ->
  name:string ->
  args:Yojson.Safe.t ->
  string

val handle_board_tool_with_outcome :
  meta:Keeper_meta_contract.keeper_meta ->
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  turn_ref:Ids.Turn_ref.t option ->
  result_projection:Tool_output.model_projection ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** [result_projection] is the projection this call's result crosses on its
    way to the model. A thread read ([masc_board_post_get]) fits each comment
    page inside it. For a Keeper with the Board reads alone
    ({!Keeper_masc_tools.Board_reads}) an answer above the projection's inline
    ceiling is cut there and says so. *)

type on_board =
  meta:Keeper_meta_contract.keeper_meta ->
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  turn_ref:Ids.Turn_ref.t option ->
  result_projection:Tool_output.model_projection ->
  Tool_name.Board_name.t ->
  Yojson.Safe.t ->
  Tool_result.result
(** One Board operation, its arguments bound to the Keeper of [meta]. *)

val run_on_board : on_board
(** Run it on the Board this process holds. *)

val set_on_board : on_board -> unit
(** Where the operations of {!handle_board_tool_with_outcome} run:
    {!run_on_board} unless this process holds no Board. A Keeper process asks
    the server. *)

module For_testing : sig
  val snapshot_execution_of_response :
    Keeper_tool_execution.t ->
    Snapshot_protocol.response ->
    Keeper_tool_execution.t

  val cut_to_inline :
    result_projection:Tool_output.model_projection ->
    Keeper_tool_execution.t ->
    Keeper_tool_execution.t
end
