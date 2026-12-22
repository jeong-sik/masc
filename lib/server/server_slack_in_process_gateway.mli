(** Server_slack_in_process_gateway — in-process Slack Socket Mode gateway.
    The Slack mirror of {!Server_discord_in_process_gateway}.

    Spawned once during server bootstrap. Forks one long-running fiber per
    Keeper's own Slack app on the server-wide [Eio.Switch.t] that:

    1. Resolves the bot identity via [auth.test] and [bots.info] and connects
       to Slack Socket Mode ({!Slack_socket_client.run}).
    2. For each triggered [Message_create] / [App_mention] event, gives the
       turn to the app's Keeper and durably accepts the exact source event
       before the socket callback returns. The socket sends its envelope ACK only after a typed durable receipt;
       the Keeper-scoped connector lane marks the source message with a receipt reaction; the Keeper Owner operation owns the
       eventual turn and connector reply.
       Before it keeps anything, the writer passes the sender gate
       ({!Server_slack_sender_gate}). A guest of the Keeper
       (RFC a-keeper-answers-its-slack-guests §3.1, §3.2) is not a turn:
       the message is written to the Keeper's guest inbox
       ({!Keeper_slack_guest_inbox}) before the ACK, and the
       {!guest_runner} is woken. A guest's reply that mentions no bot, in a thread the Keeper
       has not joined, goes to the guest inbox when the same grant called
       the Keeper in that thread. Every other writer's reply there stays
       ambient, and only a guest's reply reads the guest inbox.

    A saved message or reaction can start a turn only under the original
    owner's registration. Its identifier stays in private admission data
    and the continuation channel. It is never taken from a retry.

    An admitted ambient message leaves a durable external attention item
    and one transcript line. Only a registered operator Keeper also gets a
    [Connector_attention] stimulus and a best-effort wake. A personal Keeper
    retains the observation without waking. If the authorization state cannot
    be read, the gateway withholds the ACK so the same event can be retried.

    A person's reaction on a message the app's bot wrote is a turn, answered
    in that message's thread ({!Server_slack_reaction_turn}, RFC
    a-keeper-uses-slack-to-the-full §3.3), except under [mention_only]. A
    guest's is not taken, and a reactor turned away is told nothing. A
    reaction on any other message, or any reaction under [mention_only], is
    only counted.

    Without a Keeper app file no gateway starts, and the server still boots
    normally. A message arriving while the keeper is in flight is enqueued
    with the leaf-owned Slack delivery source for deferred delivery, not
    dropped. *)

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

(** The app a gateway serves: a Keeper's own app (RFC
    a-keeper-has-its-own-slack-app §3.3, §3.4). Every event it receives is
    that Keeper's, and it calls Slack with its own bot token. [team_id] is
    the workspace its [auth.test] named at start. *)
type gateway_app = { keeper_name : string; team_id : string; bot_token : string }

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
    is durable. An app starting again also wakes its existing guest inbox.
    [Running] is woken for a new row, and for a duplicate event
    of a row already written, since the write or the wake of that row may
    have failed after the row landed. *)

(** Why {!send_reply} did not send. *)
type reply_failure =
  | Reply_too_long
      (** A guest answer could not fit one message. No part was posted. *)
  | Reply_app_unreachable of Slack_app.token_error
      (** No bot token of the Keeper's app now; nothing was sent. Only
          [App_unreachable App_verifying] passes by itself: the app's
          [hello] has not come yet after a start or a reload, or the server
          is still reading the app files. Every other error stays until an
          operator acts: [Slack_disabled], [Slack_config_invalid] (including
          a gateway that failed to start), [App_unreachable No_app_file] and
          [App_unreachable (App_not_started _)] for a Keeper without an app
          that started, and [App_unreachable (App_closed _)] for a Keeper
          app that closed; a closed app stays closed while the server
          runs. *)
  | Reply_not_sent of Slack_rest_client.error
      (** [chat.postMessage] or [chat.postEphemeral] failed. A
          [Delivery_withdrawn] proves no message went out. Other failures
          may leave the outcome unknown. *)

val reply_failure_to_string : reply_failure -> string

val send_reply :
  authorize:(app_workspace:string -> bool) ->
  keeper_name:string ->
  clock:_ Eio.Time.clock ->
  channel_id:string ->
  thread_ts:string ->
  text:Keeper_chat_slack.Guest_reply.text ->
  (string, reply_failure) result
(** Delivers [text] as a single answer with optional native tables and
    charts. A refusal of the blocks permits a text fallback under a fresh
    authorization check. Posts to the thread [thread_ts] of [channel_id] with the bot
    token of [keeper_name]'s own app, and gives the [ts] of the posted
    message. For a guest's answer (RFC a-keeper-answers-its-slack-guests
    §3.6) that app received the message and is a member of that channel. *)

val send_ephemeral :
  authorize:(app_workspace:string -> bool) ->
  keeper_name:string ->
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
    {!send_reply}, only the bot token of [keeper_name]'s own app is used. *)

module For_testing : sig
  val wake_guest_inbox : base_path:string -> keeper_name:string -> unit
  (** The wake issued by a hot enable or a newly registered Keeper app. *)

  val from_current_socket :
    app:gateway_app ->
    (unit -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** Reject a displaced socket before its event can consume a code, including
      when the installation changed during a sender lookup. *)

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

  val after_question_ack :
    app:gateway_app -> bot_user_id:string option -> clock:_ Eio.Time.clock ->
    ?post_ephemeral:
      (authorize:(unit -> bool) -> channel_id:string -> user_id:string ->
       ?thread_ts:string -> text:string -> unit -> (unit, string) result) ->
    (Slack_gateway_state.slack_event ->
     (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    Slack_gateway_state.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** A Slack question already had its envelope acknowledged. A host failure
      can only send a private, unconfirmed notice. Never repeat the admission. *)

  val submit_event :
    app:gateway_app ->
    ?deliver:(unit -> unit) ->
    ?team_id:string ->
    ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    context_cache:Slack_context_cache.t ->
    ?set_suggested_prompts:
      (token:string ->
       channel_id:string ->
       title:string option ->
       prompts:Slack_chat_stream.suggested_prompt list ->
       (unit, Slack_chat_stream.error) result) ->
    ?approval_registry:Keeper_tool_approval_registry.t ->
    ?approval_late_store:Keeper_late_approval.t ->
    ?approval_operator_keeper_authorized:bool ->
    ?edit_message:
      (channel_id:string ->
       ts:string ->
       text:string ->
       blocks:Yojson.Safe.t list ->
       (unit, string) result) ->
    ?post_ephemeral:
      (authorize:(unit -> bool) ->
       channel_id:string ->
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
    ?team_id:string -> ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    context_cache:Slack_context_cache.t ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:(Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** Same synchronous durable ambient boundary as production. *)

  val submit_thread_message :
    app:gateway_app ->
    ?deliver:(unit -> unit) ->
    ?team_id:string -> ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    context_cache:Slack_context_cache.t ->
    ?post_ephemeral:
      (authorize:(unit -> bool) ->
       channel_id:string ->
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
      a turn in a thread the Keeper joined under the current registration.
      The guest inbox applies only to threads joined by the same grant.
      Other replies are ambient. [post_ephemeral] catches
      what the writer is told, as in {!submit_event}. *)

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
      applied by both submit lanes. [<@U…>] mentions are rendered later,
      where the bot's own mention is named as the app's Keeper (issue
      #28401). Exposed so tests can pin the mapping without a live socket. *)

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
      {!resolved_trigger_policy}, and starts the per-Keeper Socket Mode
      gateway fibers on the captured host switch when not already running.
    - When [enabled = false]: installs {!Env_config_slack.Disabled}, cancels
      and awaits all running per-Keeper gateway fibers, clears in-memory
      Keeper app state, and announces the connector change. *)
