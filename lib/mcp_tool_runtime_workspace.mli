(** Mcp_tool_runtime_workspace — session startup tool handler.

    Extracted from {!Mcp_tool_runtime} to keep the runtime
    router under the lint cap.  The handler returns
    [Tool_result.result option] — [Some] when the tool name matches,
    [None] when the dispatcher should fall through to a default handler.

    Handlers now accept [~tool_name ~start_time]
    and return structured [Tool_result.result] instead of [(bool * string)]. *)

val handle_start :
  tool_name:string -> start_time:Tool_timing.started ->
  Mcp_tool_runtime_types.context ->
  Tool_result.result option
(** [handle_start ~tool_name ~start_time ctx] handles [masc_start].

    The workspace is the one the server was started with. The tool takes no
    folder, and its answer names that workspace.

    1. **Bind agent session**: idempotent when already bound. Refused for a
       name that already names a Keeper. A failure is an error that starts with
       ["masc_start failed while binding agent session: "].
    2. **Optional task creation**: when the [task_title] argument is
       non-empty, adds the task, claims it and makes it the current one. It
       consumes the typed result from
       {!Workspace_task_create.add_task_with_result}; a failure remains an
       error and never becomes a partial-success message. *)
