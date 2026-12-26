(** The Tools of a Keeper process that the server runs
    ({!Keeper_server_tool}), on both ends of the connection. *)

val call_to_wire :
  Keeper_server_tool.call ->
  Keeper_server_tool.t ->
  args:Yojson.Safe.t ->
  Keeper_process_wire.server_call

val run :
  Keeper_server_tool.resources ->
  config:Workspace.config ->
  keeper_name:string ->
  Keeper_process_wire.server_call ->
  Keeper_process_wire.call_answer
(** The server's end. The Keeper is the one the connection belongs to, and its
    settings are those the server reads; what the turn says of itself is
    taken from the call. *)

val execution_of_answer : Keeper_process_wire.call_answer -> Keeper_tool_execution.t
(** What the Keeper's turn gets. A call whose end the server does not know
    fails with {!Failure_effect.Effect_outcome_unknown}, so the model is told
    to look before it asks again. *)
