(** The local server the TUI starts when none answers. *)

val is_health_body_ready : string -> bool
(** Pure [/health] readiness predicate: [true] iff [body] decodes via
    {!Masc_tui_protocol.Wire_common.decode_server_health} with [ok = true] and
    [ready <> Some false]. *)

val execute_start_local_server : Executor_state.t -> unit
(** Publishes {!Msg.Server_start_result} once the server is ready, refuses the
    health check, or its process has ended. A call while another waits does
    nothing: that result answers both. A server started earlier that still runs
    is waited for, and none is started beside it, because the workspace takes
    one server. Without a workspace in {!Cli_args.config.base_path}, and after
    [--no-auto-start], it starts nothing and publishes the reason. *)
