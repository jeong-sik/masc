(** x *)

val approval_ingress : unit -> Connector_ingress_lane.t option
(** The running gateway's lane for retiring approval buttons after a turn
    ends. [None] when there is no socket supervisor. *)

module For_testing : sig
  val from_current_socket :
    app:Server_slack_gateway_app.gateway_app ->
    (unit -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** Reject a displaced socket before its event can consume a code, including
      when the installation changed during a sender lookup. A pending
      verification of the same app returns a retryable refusal immediately. *)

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
    app:Server_slack_gateway_app.gateway_app -> bot_user_id:string option -> clock:_ Eio.Time.clock ->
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
    app:Server_slack_gateway_app.gateway_app ->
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
    app:Server_slack_gateway_app.gateway_app ->
    ?team_id:string -> ?user_directory:Slack_user_directory.t ->
    ?bot_user_id:string ->
    context_cache:Slack_context_cache.t ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:(Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** Same synchronous durable ambient boundary as production. *)

  val submit_thread_message :
    app:Server_slack_gateway_app.gateway_app ->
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
      Each invitation has its own registration.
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
