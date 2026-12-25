(** Runtime_settings — typed runtime parameter declarations.

    Each parameter is registered with {!Runtime_params.register} at
    module load.  Public params expose the [_ Runtime_params.param]
    handle so callers reach values via [Runtime_params.get
    Runtime_settings.<param>].

    The params of a Keeper's turn and proactive wakes are declared in
    [Keeper_config], and those of the connectors in [Connector_trigger_params].
    The settings screens reach every param by its string key. *)

(** {1 Keeper diagnostics} *)

val keeper_checkpoint_history_retained : int Runtime_params.param
(** How many past checkpoints of a session are kept beside the canonical one.
    Each is a whole checkpoint, 111MB on a live keeper, and one dashboard
    checkpoint request decodes every one it finds beyond the newest, which is
    what caps the range at \[0, 12\]. *)

val keeper_checkpoint_save_min_interval_sec : float Runtime_params.param
(** Minimum interval (seconds) between mid-turn [After_tool_results_appended]
    and message-appending [After_context_injection] checkpoint writes during a
    Keeper's tool loop. [0.0] persists every boundary immediately; positive
    values pace subsequent tool-result and message-appending context-injection
    writes to at least this interval. Turn close ([finalize]),
    [After_assistant_collected] (including open [ToolUse] cycles for crash
    recovery), input-wait transitions, and rejected-response drops always
    persist immediately. Range \[0.0, 600.0\], default [30.0]. *)

val keeper_chat_redact_identity_scalars : bool Runtime_params.param
(** Whether identity scalars (a [user:] login in a GitHub hosts.yml) mined
    from keeper secret files are masked as [REDACTED] in chat text and tool
    output. Credential-shaped values (tokens, passwords) are always masked;
    this switch governs only the identity half. *)

(** {1 Dashboard rendering} *)

val dashboard_max_path_length : int Runtime_params.param
(** Path truncation cap (chars).  Range \[10, 200\].  Default 30. *)

val dashboard_max_message_length : int Runtime_params.param
(** Message-body truncation cap (chars).  Range \[10, 500\].
    Default 35. *)

val dashboard_max_pending_tasks : int Runtime_params.param
(** Pending-task display cap.  Range \[1, 50\].  Default 5. *)

val dashboard_max_recent_messages : int Runtime_params.param
(** Recent-message display cap.  Range \[1, 50\].  Default 5. *)

val dashboard_min_border_length : int Runtime_params.param
(** Section-border minimum length.  Range \[20, 200\].  Default 45. *)

(** {1 Retention} *)

val task_archive_retention_days : int Runtime_params.param
(** How many days a terminal task stays in the live backlog before the
    periodic maintenance pass moves it to [tasks-archive.json]. The pass is
    archive-first ({!Workspace_gc.archive_terminal_tasks}): the archive takes
    the task before the backlog commit drops it, and non-terminal tasks are
    never archived.
    {!Workspace_gc.archive_terminal_tasks} has no default retention policy of
    its own; this param is the horizon the maintenance loop supplies. Range
    \[1, 365\], default 30. A change takes effect on the next 24h maintenance
    pass. *)

(** {1 Initialization} *)

val ensure_init : unit -> unit
(** [ensure_init ()] forces module-load side effects so every
    param is registered before
    {!Runtime_params.restore} runs.  Called from server bootstrap.
    Touches each param via [Runtime_params.get] — drift here would
    leave some params unregistered, breaking restore. *)

val keeper_build_cleanup_enabled : bool Runtime_params.param
val keeper_build_cleanup_interval_sec : float Runtime_params.param
val keeper_build_cleanup_retention_sec : float Runtime_params.param
val keeper_remote_workspace_cleanup_enabled : bool Runtime_params.param
val keeper_remote_workspace_cleanup_retention_sec : float Runtime_params.param
val keeper_remote_workspace_cleanup_timeout_sec : float Runtime_params.param
