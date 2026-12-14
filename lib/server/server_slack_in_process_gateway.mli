(** Server_slack_in_process_gateway — in-process Slack Socket Mode gateway.
    The Slack mirror of {!Server_discord_in_process_gateway}.

    Spawned once during server bootstrap. Forks one long-running fiber per
    Slack app (the shared app, and each Keeper's own app) on the server-wide
    [Eio.Switch.t] that:

    1. Resolves the bot identity via [auth.test] (non-fatal for the shared
       app; a Keeper's app also needs [bots.info]) and connects to Slack
       Socket Mode ({!Slack_socket_client.run}).
    2. For each triggered [Message_create] / [App_mention] event, looks up the
       channel→keeper binding and durably accepts the exact source event before
       the socket callback returns. The socket sends its envelope ACK only after a typed durable receipt;
       the Keeper-scoped connector lane projects the threaded status notice; the Keeper Owner operation owns the
       eventual turn and connector reply.
       Before it accepts anything, the writer is judged once the Keeper is
       known ({!Slack_sender_access}): where accounts are in force, only a
       Slack account linked to a masc person who may send that Keeper a turn
       gets one. Another writer gets an ephemeral (the link page for an
       unlinked account) and no turn, and the envelope is ACKed; a zone that
       cannot be trusted refuses the envelope so that Slack sends it again.

    Ambient parity with the Discord gateway: a human message that
    fails the trigger policy is persisted as durable external attention plus a
    single chat-store user line, committed as a durable [Connector_attention]
    stimulus, and followed by a best-effort wake hint for the bound keeper.
    Reactions are record-only observability signal on both connectors; a
    reaction never starts a turn.

    Off by default: if [SLACK_APP_TOKEN] is unset the shared app logs a
    warning and does not start, and Keeper app files still do; the server
    still boots normally. A message
    arriving while the keeper is in flight is enqueued with the leaf-owned
    Slack delivery source for deferred delivery, not dropped. *)

val default_trigger_policy : Slack_gateway_state.trigger_policy
(** Policy used when none is configured (empty/unset): the quiet,
    mention-triggered baseline ([Mention_or_thread]). *)

type trigger_policy_toml_load =
  | Runtime_toml_missing
  | Trigger_policy_missing
  | Trigger_policy_loaded of Slack_gateway_state.trigger_policy
(** Typed result of reading the optional Slack trigger policy from
    [runtime.toml]. Missing file/key are deliberate no-config outcomes; a
    present value has already passed the canonical policy parser. *)

type trigger_policy_load_error =
  | Runtime_toml_unreadable of { path : string; detail : string }
  | Runtime_toml_invalid of { path : string; detail : string }
  | Trigger_policy_invalid of { path : string; detail : string }
(** Fail-closed configuration errors. They are never converted to the default
    policy: an unparseable [slack.trigger_policy] stops the gateway rather than
    running it on a stance the operator did not write. *)

val load_trigger_policy_from_toml :
  path:string -> (trigger_policy_toml_load, trigger_policy_load_error) result
(** Read and validate the Slack trigger policy at [path]. *)

val trigger_policy_load_error_to_string : trigger_policy_load_error -> string

val resolved_trigger_policy :
  unit -> (Slack_gateway_state.trigger_policy, trigger_policy_load_error) result
(** runtime.toml > default, the same precedence the Discord sibling applies.
    The [slack.trigger_policy] key answers when present and valid; an invalid
    value is a load error (never a silent default); a missing file, missing key
    or blank value yields {!default_trigger_policy}. There is no env plane —
    which inbound messages start a turn is written in the config file. *)

val apply_trigger_policy :
  ?commit_order:Runtime.config_commit_order ->
  ?clear_override_for_base_path:string ->
  ?actor:string ->
  Slack_gateway_state.trigger_policy ->
  unit
(** Publish a live Slack trigger policy behind the shared policy-sync mutex
    and [commit_order] fence so concurrent [config/patch] and hot-enable
    transitions never revert a newer committed policy. *)

(** The app a gateway serves (RFC a-keeper-has-its-own-slack-app §3.3,
    §3.4). The shared app finds the Keeper by its binding rows and drops an
    event whose row names a Keeper with its own app. A Keeper's own app
    always picks that Keeper. Each calls Slack with its own bot token. *)
type gateway_app =
  | Shared_gateway
  | Keeper_gateway of { keeper_name : string; team_id : string; bot_token : string }

type chosen_keeper
(** The Keeper a thread reply already resolved, handed on so both lanes use
    it. *)

module For_testing : sig
  val submit_event :
    app:gateway_app ->
    ?deliver:(unit -> unit) ->
    ?binding:chosen_keeper ->
    ?team_id:string ->
    ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    ?context_cache:Slack_context_cache.t ->
    ?set_suggested_prompts:
      (token:string ->
       channel_id:string ->
       title:string option ->
       prompts:Slack_chat_stream.suggested_prompt list ->
       (unit, Slack_chat_stream.error) result) ->
    ?download_file:
      (token:string ->
       url:string ->
       max_bytes:int ->
       (Slack_rest_client.downloaded_file, Slack_rest_client.error) result) ->
    ?approval_registry:Keeper_tool_approval_registry.t ->
    ?approval_late_store:Keeper_late_approval.t ->
    ?approval_trigger_policy:Slack_gateway_state.trigger_policy ->
    ?approval_operator_keeper_authorized:bool ->
    ?edit_message:
      (channel_id:string ->
       ts:string ->
       text:string ->
       blocks:Yojson.Safe.t list ->
       (unit, string) result) ->
    ?post_ephemeral:
      (channel_id:string ->
       user_id:string ->
       ?thread_ts:string ->
       text:string ->
       unit ->
       (unit, string) result) ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:
      (Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    clock:_ Eio.Time.clock ->
    base_dir:string ->
    Slack_socket_client.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

  val submit_ambient_event :
    app:gateway_app ->
    ?binding:chosen_keeper ->
    ?team_id:string -> ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    ?context_cache:Slack_context_cache.t ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:(Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** Same synchronous durable ambient boundary as production. [binding] is
      the Keeper a caller already resolved; without it the rows decide. *)

  val submit_thread_message :
    app:gateway_app ->
    ?deliver:(unit -> unit) ->
    ?team_id:string -> ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    ?context_cache:Slack_context_cache.t ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:(Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** A person's channel thread reply the trigger policy left to the host:
      a turn in a thread the Keeper joined, ambient otherwise. *)

  val suggested_prompts_for_keeper :
    keeper_name:string ->
    context_entities:Slack_gateway_state.app_context_entity list ->
    current_task_id:string option ->
    board_interests:string list ->
    string * Slack_chat_stream.suggested_prompt list
  (** Pure builder for Keeper-tailored [assistant.threads.setSuggestedPrompts]
      starters, exposed for unit tests. *)

  val resolve_event_identity :
    ?user_directory:Slack_user_directory.t ->
    Slack_socket_client.slack_event ->
    Slack_socket_client.slack_event
  (** Inbound identity rendering (issue #28376): the author display label,
      applied by both submit lanes before the channel binding is read.
      [<@U…>] mentions are rendered after the binding, where the bot's own
      mention can be named as the bound Keeper (issue #28401). Exposed so
      tests can pin the mapping without a live socket. *)

  val record_external_attention :
    base_dir:string ->
    keeper_name:string ->
    team_id:string option ->
    channel_id:string ->
    channel_name:string option ->
    thread_ts:string option ->
    ts:string ->
    user_id:string ->
    user_name:string option ->
    content:string ->
    mentions_bot:bool ->
    route:string ->
    urgency:Keeper_external_attention.urgency ->
    (Keeper_external_attention.item, string) result
  (** The durable attention producer used by both the triggered and ambient
      lanes; exposed for durable round-trip tests. *)
end

val prepare_without_gateway : state:Mcp_server.server_state -> unit
(** Resolve app discovery for the stdio owner, which starts no gateway.
    Keep shared routes available and refuse unverified app-specific replies. *)

val start :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  state:Mcp_server.server_state ->
  unit
(** Fork one gateway fiber for the shared app when its app-level token is
    set, and one for each Keeper app file that starts (RFC
    a-keeper-has-its-own-slack-app §3.3, §3.7). Returns immediately. Warnings and the eventual
    gateway crash (if any) are emitted via [Log.Server]. Cancellation
    propagates through [~sw]. Resolves and publishes the configured trigger
    policy before disabled/credential admission. Invalid policy is retained
    as the startup error even when no app token is configured. *)

val reload_keeper_app :
  state:Mcp_server.server_state ->
  keeper_name:string ->
  app_token:string ->
  bot_token:string ->
  (unit, string) result
(** Live hot-reload for one Keeper's dedicated Slack app: cancels any prior
    gateway fiber for [keeper_name], updates {!Slack_apps.upsert_keeper_app}
    to [Starting], and immediately forks a supervised gateway fiber when the
    in-process gateway supervisor is running. Returns [Error] (and marks the
    Keeper app {!Slack_app.Gateway_unavailable} rather than leaving it wedged
    in [Verifying]) when the gateway supervisor failed startup or has stopped. *)

val stop_keeper_app : keeper_name:string -> unit
(** Cancel any running dedicated Slack app fiber for [keeper_name] and remove
    its entry via {!Slack_apps.remove_keeper_app}. *)

val reconcile_rows_remain_keeper_apps : state:Mcp_server.server_state -> unit
(** Re-evaluate Keeper apps paused in {!Slack_app.Rows_remain} or by a
    previous {!Slack_app.Rows_unreadable} error.
    Intended to run after a Slack shared-binding unbind or ownership-transfer
    bind while holding the Slack apps CRUD mutex: skips when discovery is
    pending, the shared gateway has a startup error, or Slack is unavailable;
    drops stale entries for undeclared Keepers; refreshes remaining channel/DM
    lists when rows still exist; and automatically validates and hot-reloads
    the saved [.toml] file via {!reload_keeper_app} as soon as a declared
    Keeper has zero remaining shared rows. Other refusals are left alone. *)

val reload_shared_credentials : unit -> (unit, string) result
(** Live hot-reload for the server-wide shared Slack app credentials: stops any
    running shared gateway controller, resets shared connection/workspace state,
    and restarts ONLY the supervised shared gateway when the Slack connector is
    enabled and a shared app token is configured. Running dedicated Keeper apps
    are never disturbed. *)
val set_enabled :
  ?commit_order:Runtime.config_commit_order ->
  enabled:bool ->
  unit ->
  (unit, string) result
(** In-process hot-enable / hot-disable for the Slack connector without
    restarting the server. Runs on the owner domain and serializes concurrent
    lifecycle transitions. When [commit_order] is supplied, any call older than
    an already-applied [runtime.toml] commit is treated as superseded and
    returns [Ok ()] without overwriting newer live state.
    - When [enabled = true]: installs {!Env_config_slack.Enabled}, validates
      {!resolved_trigger_policy}, and starts the shared and per-Keeper Socket
      Mode gateway fibers on the captured host switch when not already running.
    - When [enabled = false]: installs {!Env_config_slack.Disabled}, cancels
      and awaits all running shared and per-Keeper gateway fibers, clears
      in-memory Keeper app state and shared gateway connection state, and
      announces the connector change. *)
