(** Read-only static validation of proposed SKILL.md bytes in an exported
    artifact. Accepts [artifact] and [package_id] and returns the validation result
    with the exact source digest. *)
val handle :
  config:Workspace.config -> args:Yojson.Safe.t -> Keeper_tool_execution.t
