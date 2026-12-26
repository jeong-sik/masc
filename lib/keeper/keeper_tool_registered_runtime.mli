(** Runtime adapter for registered backend tools available to keeper turns.

    Direct and tag handlers share the session requirement checked against the
    selected and current catalog after argument preparation. A tag handler resolves its
    Keeper in [config.base_path]. A refusal or lost result cannot cause
    another dispatch. *)

val handle_registered_tool_with_outcome :
  config:Workspace.config ->
  keeper_name:string ->
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t option
