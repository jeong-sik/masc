(** Tool_workspace — Workspace management MCP tools (status / check /
    heartbeat) and the goal tools.

    Type re-exports preserve identity with the source modules:
    - {!context} = {!Workspace_types.context}
    - {!assertion_kind} = {!Workspace_assertions.assertion_kind}

    Callers can interleave these types freely with the source
    modules' types.

    Internal: ~50+ helpers stay private — [safe_resolve_agent_name] / [safe_current_task],
    [resolve_current_binding],
    [assertion_kind_to_string], plus per-tool handlers
    ([handle_status], [handle_check], [handle_heartbeat]).
    All consumed only inside the pipeline of the dispatch entries
    ({!dispatch_for_credential}, {!dispatch_for_keeper}). *)

(** {1 Context} *)

(** Per-call context.  Concrete record — callers construct via
    [{ Tool_workspace.config; agent_name }] at the dispatch site. *)
type context = Workspace_types.context =
  { config : Workspace.config
  ; agent_name : string
  }

(** {1 Assertion kinds} *)

(** Agent_stream-state assertion targets used by the
    [masc_check] tool.  Re-export of
    {!Workspace_assertions.assertion_kind} — type identity
    preserved.  Adding a constructor requires update in
    {!Workspace_assertions} (the SSOT) and propagates here
    automatically. *)
type assertion_kind = Workspace_assertions.assertion_kind =
  | Task_claimed
  | Current_task_set

(** {1 Dispatch} *)

(** [dispatch_for_credential ~caller ctx ~name ~args] routes [name] for an
    MCP client to the appropriate private handler ([handle_status],
    [handle_check], [handle_heartbeat], or a goal handler). Returns [None]
    when [name] is not a workspace tool — caller treats as "not my tool".

    Captures [start_time] at entry and threads [~tool_name:name
    ~start_time] to every handler so callers do not need to
    supply timing data.

    Status results are producer snapshots. Callers may pass [if_revision]
    to receive an [unchanged] envelope when the rendered snapshot and its
    task-list projection have not changed.

    [caller] resolves who the client's credential acts for
    ({!Mcp_server_eio_caller_identity.credential_caller}). Only a Goal write
    asks it, and its row names the answer; an [Error] refuses the write. *)
val dispatch_for_credential :
  caller:(unit -> (Goal_event_row.caller, string) result) ->
  context -> name:string -> args:Yojson.Safe.t -> Tool_result.result option

(** Keeper-model dispatch uses Keeper-facing semantic capability names in
    rendered follow-up guidance. The call is the Keeper [ctx.agent_name]'s
    own turn, and a Goal row it causes names that Keeper. *)
val dispatch_for_keeper :
  context -> name:string -> args:Yojson.Safe.t -> Tool_result.result option
