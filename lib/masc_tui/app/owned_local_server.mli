(** The local server the TUI starts when none answers. *)

val probe : Executor_state.t -> (unit, string) result option
(** One attempt at the public readiness and identity probes. [None] while
    starting, [Some (Error _)] for a refusal or an invalid response. *)

val execute_start_local_server : Executor_state.t -> unit
(** Publishes {!Msg.Server_start_result} once the server is ready, refuses the
    health check, or its process has ended. A call while another waits does
    nothing: that result answers both. A server started earlier that still runs
    is waited for, and none is started beside it, because the workspace takes
    one server. Without a workspace in {!Cli_args.config.base_path}, and after
    [--no-auto-start], it starts nothing and publishes the reason. *)
