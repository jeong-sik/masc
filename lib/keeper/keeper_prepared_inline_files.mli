(** One file operation a producer has already opened. The bundle opens [Edit]
    and [Write] operations ahead of the SDK batch; [Keeper_tools_agent_core_handler]
    consumes the operation through [?prepared_file]. The consumer still checks
    current confinement and owner, and the token supplies no authorization or
    replay evidence. *)
type operation =
  | Read of Keeper_tool_filesystem_runtime.prepared_read
  | Edit of Keeper_tool_filesystem_runtime.prepared_edit
  | Write of Keeper_tool_filesystem_runtime.prepared_write
