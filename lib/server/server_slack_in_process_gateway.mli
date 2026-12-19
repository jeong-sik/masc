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
       the Keeper-scoped connector lane marks the source message with a receipt reaction; the Keeper Owner operation owns the
       eventual turn and connector reply.
       Before it keeps anything, the writer passes the sender gate once the
       Keeper is known ({!Server_slack_sender_gate}). A guest of the Keeper
       (RFC a-keeper-answers-its-slack-guests §3.1, §3.2) is not a turn:
       the message is written to the Keeper's guest inbox
       ({!Keeper_slack_guest_inbox}) before the ACK, and the
       {!guest_runner} is woken. A guest's reply that mentions no bot, in a thread the Keeper
       has not joined, goes to the guest inbox when a guest called the
       Keeper in that thread; every other writer's reply there stays
       ambient, and only a guest's reply reads the guest inbox.

    Ambient parity with the Discord gateway: a human message that
    fails the trigger policy is persisted as durable external attention plus a
    single chat-store user line, committed as a durable [Connector_attention]
    stimulus, and followed by a best-effort wake hint for the bound keeper,
    once its writer passes the same sender gate.

    A person's reaction on a message the app's bot wrote is a turn, answered
    in that message's thread ({!Server_slack_reaction_turn}, RFC
    a-keeper-uses-slack-to-the-full §3.3), except under [mention_only]. A
    guest's is not taken, and a reactor turned away is told nothing. A
    reaction on any other message, or any reaction under [mention_only], is
    only counted.

    Off by default: with neither shared token the shared app does not start
    and logs that at info level; with only [SLACK_BOT_TOKEN] it warns that
    [SLACK_APP_TOKEN] is missing. Keeper app files start either way, and the
    server still boots normally. A message
    arriving while the keeper is in flight is enqueued with the leaf-owned
    Slack delivery source for deferred delivery, not dropped. *)

val default_trigger_policy : unit -> Slack_gateway_state.trigger_policy
(** Policy used when none is configured (empty/unset): the value this build's
    config/runtime.toml holds. Raises {!Env_config_core.Config_error} when
    that value does not parse, which is a broken build. *)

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

(** Whether a guest walk runner answers the guest inboxes of this process. *)
type guest_runner =
  | Not_running
      (** No runner started, or the one that did has stopped. A guest's
          message is still written and ACKed, and the guest is told, once
          per row, that the Keeper cannot answer now
          ({!Server_slack_guest_notice.Cannot_answer}). The row waits for
          the next start of a runner, which drains it. *)
  | Running of (engine_name:string -> unit)
      (** Asks the runner to look at the inbox of the Keeper of
          [engine_name] again. Returns at once: Slack waits for the ACK. *)

val guest_runner : guest_runner Atomic.t
(** [Not_running] until the server's runner is made
    ({!Server_slack_guest_runner.start}), and again once it stops. Read
    each time the gateway ACKs a guest's message, after its [received] row
    is durable. [Running] is woken for a new row, and for a duplicate event
    of a row already written, since the write or the wake of that row may
    have failed after the row landed. *)

(** Why {!send_reply} did not send. *)
type reply_failure =
  | Reply_app_unreachable of Slack_app.token_error
      (** No bot token of that app now; nothing was sent. Only
          [App_unreachable App_verifying] passes by itself: the app's
          [hello] has not come yet after a start or a reload, or the server
          is still reading the app files. Every other error stays until an
          operator acts: [Slack_disabled], [Slack_config_invalid] (including
          a gateway that failed to start), [Shared_token_unset] for the
          shared app, and [App_unreachable (App_closed _)] for a Keeper app
          that closed, that is gone, or that the shared app now speaks for
          ([Gateway_unavailable]); a closed app stays closed while the
          server runs. *)
  | Reply_not_sent of Slack_rest_client.error
      (** [chat.postMessage] or [chat.postEphemeral] failed. The message may
          still have arrived. *)

val reply_failure_to_string : reply_failure -> string

val send_reply :
  app:Slack_app.t ->
  clock:_ Eio.Time.clock ->
  channel_id:string ->
  thread_ts:string ->
  text:string ->
  (string, reply_failure) result
(** Posts [text] once to the thread [thread_ts] of [channel_id] with the bot
    token of [app], and gives the [ts] of the posted message. For a guest's
    answer (RFC a-keeper-answers-its-slack-guests §3.6) [app] is the app the
    inbox's [received] row names: the one that received the message, which
    is a member of that channel. Only that app's token is used; the shared
    app does not answer for a Keeper app, nor the other way round. *)

val send_ephemeral :
  app:Slack_app.t ->
  clock:_ Eio.Time.clock ->
  channel_id:string ->
  user_id:string ->
  thread_ts:string option ->
  text:string ->
  (unit, reply_failure) result
(** Posts [text] once with [chat.postEphemeral], seen only by [user_id] in
    [channel_id], in the thread [thread_ts] when given: the way the sender
    gate tells a writer it turns away. Slack shows an ephemeral in a thread
    only once the thread has a reply, so a notice about the message that
    starts a thread goes without [thread_ts], as the gate's does. Like
    {!send_reply}, only the bot token of [app] is used: for a guest's
    notice (RFC a-keeper-answers-its-slack-guests §3.6) the app the inbox's
    [received] row names. *)

module For_testing : sig
  val with_sender_team :
    clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
    ?user_directory:Slack_user_directory.t ->
    Slack_gateway_state.slack_event ->
    (Slack_gateway_state.slack_event, Slack_gateway_state.ingress_refusal) result
  (** A person's message or mention that names no writer's workspace gets
      the one [users.info] names (#60466). Every socket event passes it
      before its path. A failed or late answer is a retryable refusal; a
      bot, an answer without the workspace and an absent directory leave
      the event as it came. *)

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
    ?reaction_reads:Server_slack_reaction_turn.reads ->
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
    ?post_ephemeral:
      (channel_id:string ->
       user_id:string ->
       ?thread_ts:string ->
       text:string ->
       unit ->
       (unit, string) result) ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:(Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** A person's channel thread reply the trigger policy left to the host:
      a turn in a thread the Keeper joined; the guest inbox for a guest in a
      thread a guest called; ambient otherwise. [post_ephemeral] catches
      what the writer is told, as in {!submit_event}. *)

  val app_bot_token : Slack_app.t -> (string, Slack_app.token_error) result
  (** The bot token {!send_reply} would post with for that app. *)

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
