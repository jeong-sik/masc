(** Notify — macOS desktop notices for the operator of the server's host.

    Posted through terminal-notifier when it is on [PATH], otherwise through
    osascript; a host with neither posts nothing and starts no process. The
    notifier is found by scanning [PATH], not by spawning a probe, and it is
    the only process this module runs. *)

val notifier_timeout_sec : float
(** Wall-clock bound on the one notifier process, in seconds. Measured posts
    take under half a second; the bound exists for the notifier that never
    returns, such as one blocked on a permission dialog. *)

val dashboard_url : string -> string option
(** The full URL of a dashboard route such as ["/keepers/x/config"]: the
    server's public base URL, then ["/dashboard/#"], then the route. [None]
    in a process that serves no HTTP. *)

val notify_operator :
  group:string ->
  dashboard_path:string ->
  subtitle:string ->
  message:string ->
  sound:bool ->
  unit
(** Post a notice titled "MASC". [group] names the notice's slot:
    terminal-notifier replaces an earlier notice in the same group; osascript
    keeps both.

    A click on a terminal-notifier notice opens [dashboard_path], a dashboard
    route such as ["/work/inbox"], at the server's base URL in the default
    browser. An osascript notice has no click action.

    Returns when the notifier has exited or its bound has passed. A notifier
    still running at the bound is stopped with SIGTERM, then SIGKILL after
    {!Process_eio.child_exit_grace_seconds}, so the call returns within the
    bound plus two of those. Every failure is a log line and none reaches the
    caller, except Eio cancellation, which is re-raised. *)

val withdraw_operator_notice : group:string -> unit
(** Take the notice in [group] off the desktop, when terminal-notifier posted
    it and it is still there. A notice osascript posted stays. Bounded and
    logged as {!notify_operator} is. *)
