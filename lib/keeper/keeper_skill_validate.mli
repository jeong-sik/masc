(** Read-only static validation of proposed SKILL.md bytes in an exported
    artifact. [descriptors] is the caller's frozen admitted Tool surface.
    Accepts [artifact] and [package_id] and returns the validation result
    with the exact source digest. *)
val handle :
  descriptors:Keeper_tool_descriptor.t list ->
  draft_context:(Keeper_capability_surface.t * string) option ->
  config:Workspace.config -> args:Yojson.Safe.t -> Keeper_tool_execution.t
