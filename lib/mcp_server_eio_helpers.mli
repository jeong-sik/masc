(** Mcp_server_eio_helpers — small utility functions extracted
    from [mcp_server_eio.ml] so [mcp_server_eio.ml] and
    [mcp_tool_runtime.ml] can share them without a circular
    dependency.

    Both helpers re-raise [Eio.Cancel.Cancelled] so an ambient
    cancel is propagated, then catch and log every other
    exception so a single bad message cannot bring the SSE loop
    down. *)

val mcp_exn_level_and_tag : exn -> Log.level * string
(** Severity and grep prefix for an exception logged via {!log_mcp_exn}.
    Recognised I/O / parse / control-flow exceptions ([Sys_error] /
    [Fs_compat.Append_io_error] / [Failure] / [Not_found] / [End_of_file] /
    [Yojson.Json_error] /
    [Yojson.Safe.Util.Type_error]) map to [(Log.Info, "")]; any other exception
    maps to [(Log.Warn, "[UNEXPECTED] ")].  Exposed so the regression suite can
    prove an unrecognised exception is not emitted at [Info]
    (docs/spec/18-log-severity-taxonomy.md). *)

val log_mcp_exn : label:string -> exn -> unit
(** Log an MCP server-side exception at the severity given by
    {!mcp_exn_level_and_tag} (recognised → [Info], unrecognised → [Warn]),
    rather than a hardcoded level.  The ["[UNEXPECTED] "] prefix on the
    unrecognised branch is what operators grep for to find genuine surprises
    versus routine I/O / parse failures.  Emits exactly one line. *)

val wait_for_message_eio :
  clock:_ Eio.Time.clock ->
  Session.registry ->
  agent_name:string ->
  timeout:float ->
  Yojson.Safe.t option
(** Poll the session registry for a queued message for
    [agent_name], sleeping [2.0] s between polls via
    [Eio.Time.sleep], up to [timeout] seconds elapsed.

    Side effects:
    - Registers the agent's session if absent (failures are
      logged via {!log_mcp_exn} and swallowed).
    - Marks the session as listening for the duration of the
      wait and clears the flag on every exit path
      (timeout, message, exception, cancel).

    Returns:
    - [Some msg] when a message arrived before the deadline;
    - [None] on timeout, on [register]-failure mid-wait, or on a
      non-cancel exception during the loop;
    - [Eio.Cancel.Cancelled] is propagated unchanged. *)

val auth_refusal_data : Masc_domain.masc_error -> Yojson.Safe.t
(** The structured data of a tool call refused for its caller's permission:
    that nothing ran, and the error's stable code. *)
