(** Keeps the socket of every connected Slack app open, turns apps on and off, and says how each one stands. *)

val approval_ingress : unit -> Connector_ingress_lane.t option
(** The running gateway's lane for retiring approval buttons after a turn
    ends. [None] when there is no socket supervisor. *)

val prepare_without_gateway : state:Mcp_server.server_state -> unit
(** Resolve app discovery for the stdio owner, which starts no gateway.
    Every Keeper app is closed, so replies through it are refused. *)

val start :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  state:Mcp_server.server_state ->
  unit
(** Fork one gateway fiber for each Keeper app file that starts (RFC
    a-keeper-has-its-own-slack-app §3.3, §3.7). Returns immediately. Warnings and the eventual
    gateway crash (if any) are emitted via [Log.Server]. Cancellation
    propagates through [~sw]. Resolves and publishes the configured trigger
    policy before disabled/credential admission. Invalid policy is retained
    as the startup error even when no app file is present. *)

val reload_keeper_app :
  state:Mcp_server.server_state ->
  Server_slack_app_token_check.checked ->
  (unit, string) result
(** Live hot-reload for one Keeper's dedicated Slack app: cancels any prior
    gateway fiber for [keeper_name], updates {!Slack_apps.upsert_keeper_app}
    to [Bot_checked] while waiting for hello, and forks a supervised gateway fiber when the
    in-process gateway supervisor is running. Returns [Error] (and marks the
    Keeper app {!Slack_app.Gateway_unavailable} rather than leaving it wedged
    in [Verifying]) when the gateway supervisor failed startup or has stopped. *)

val stop_keeper_app : keeper_name:string -> unit
(** Cancel any running dedicated Slack app fiber for [keeper_name] and remove
    its entry via {!Slack_apps.remove_keeper_app}. *)

val set_enabled :
  ?commit_order:Runtime_config_projection.config_commit_order ->
  enabled:bool ->
  unit ->
  (unit, string) result
(** In-process hot-enable / hot-disable for the Slack connector without
    restarting the server. Runs on the owner domain and serializes concurrent
    lifecycle transitions. When [commit_order] is supplied, any call older than
    an already-applied [runtime.toml] commit is treated as superseded and
    returns [Ok ()] without overwriting newer live state.
    - When [enabled = true]: installs {!Env_config_slack.Enabled}, validates
      {!Server_slack_trigger_policy.resolved_trigger_policy}, and starts the per-Keeper Socket Mode
      gateway fibers on the captured host switch when not already running.
    - When [enabled = false]: installs {!Env_config_slack.Disabled}, cancels
      and awaits all running per-Keeper gateway fibers, clears in-memory
      Keeper app state, and announces the connector change. *)
