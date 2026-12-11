(** Channel_gate_slack_state — Slack in-process connector state.

    Implements {!Channel_gate_connector.S} so it can be registered at server
    startup via [Channel_gate_connector.register (module Channel_gate_slack_state)].
    The in-process Slack gateway ({!Slack_socket_client}) is the
    only transport. Internal helpers are hidden — only the
    {!Channel_gate_connector.S} surface plus the in-process gateway support is
    public. Status captures the effective runtime trigger policy on each read,
    including while disconnected; transport lifecycle is reported separately. *)

include Channel_gate_connector.S

(** {1 In-process gateway support} *)

(** Which row answered for a message. *)
type binding_match =
  | Channel_binding of { bound_channel_id : string }
  | Direct_messages_binding of { team_id : string }
      (** The workspace's direct-messages row
          ({!Channel_gate_slack_dm_binding}). *)

type keeper_binding_resolution = {
  keeper_name : string;
  incoming_channel_id : string;
  matched : binding_match;
}

val resolve_keeper_result :
  channel_id:string ->
  conversation:Slack_gateway_state.conversation_kind option ->
  team_id:string option ->
  (keeper_binding_resolution option,
   Channel_gate_binding_store.binding_store_error) result
(** The channel's own row, else, for a {!Slack_gateway_state.Direct_message}
    in workspace [team_id], that workspace's direct-messages row. Without a
    [team_id] a direct message has only its channel row. Store read failures
    remain typed and distinct from an unbound message. *)

val resolve_session_keeper_result :
  channel_id:string ->
  team_id:string option ->
  (keeper_binding_resolution option,
   Channel_gate_binding_store.binding_store_error) result
(** The Keeper an agent session in [channel_id] can belong to: the channel's
    own row, else workspace [team_id]'s direct-messages row. A session event
    names no conversation kind, so this does not decide whether the channel
    is a direct message: the caller compares the Keeper's operation sources
    with the session's channel and thread. *)

val bind_direct_messages :
  team_id:string -> keeper_name:string -> actor_name:string ->
  (Yojson.Safe.t, string) result
(** Give every direct message to the app in [team_id] to [keeper_name],
    replacing the workspace's previous row. [Ok] is the connector's status
    after the change, as [bind] answers. *)

val unbind_direct_messages :
  ?expected_keeper_name:string ->
  team_id:string -> actor_name:string -> unit -> (Yojson.Safe.t, string) result
(** Remove the workspace's row, only while [expected_keeper_name] owns it when
    given. The errors are [bind]'s: ["binding not found"], ["binding changed"]. *)

val bound_direct_messages :
  keeper_name:string ->
  (string list, Channel_gate_binding_store.binding_store_error) result
(** The workspaces whose direct-messages row names [keeper_name], read on
    every call. *)

val read_bindings_result :
  unit ->
  (Channel_gate_binding_store.binding list,
   Channel_gate_binding_store.binding_store_error) result
(** All bindings in the store. The socket gateway resolves per channel; the
    slack-lane poll fiber iterates the whole list to know what to collect. *)

val record_ready : bot_user_id:string -> unit
(** Called by the in-process gateway's hello handler. Stores the bot identity
    that {!status_json} reports as [bot_user_id] / [last_ready_at]. *)

val record_workspace_id : string -> unit
(** Record the Slack team/workspace ID returned by [auth.test]. *)

val current_workspace_id : unit -> string option
val clear_workspace_id : unit -> unit

val record_startup_error : string -> unit
val clear_startup_error : unit -> unit
(** Record/clear a fail-closed gateway bootstrap error. [status_json] exposes a
    recorded error as [status = "unhealthy"] instead of presenting an invalid
    configuration as an ordinary disconnected connector. *)

(** Why the connector cannot do its job. Closed sum: the config boundary
    reports the connector disabled or misconfigured ([Connector_unavailable]
    carries its operator-facing reason), or one of the two credentials is
    unset or blank. The app token is named first because without it the
    gateway never starts at all. *)
type credential_error =
  | Connector_unavailable of string
  | Missing_app_token
  | Missing_bot_token

val credential_error : unit -> credential_error option
(** The current verdict, read from the config boundary at call time. [None]
    when the connector is enabled and both tokens are present. This is the
    value {!status_json} folds into its [error] field. *)

val credential_error_message : credential_error -> string
(** Operator-facing message for one verdict. Total; never blank. *)

(** Typed failure modes for Slack REST actions. Closed sum. *)
type send_error =
  | Missing_token
  | Rest_error of Slack_rest_client.error

val pp_send_error : Format.formatter -> send_error -> unit

val send_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  channel_id:string ->
  content:string ->
  ?reply_to_message_id:string ->
  unit ->
  (string, send_error) result
(** Post a single message to a Slack channel via [chat.postMessage]. Returns
    the created message [ts]. [reply_to_message_id] (a Slack [ts]) posts a
    threaded reply. Bot token resolved from [SLACK_BOT_TOKEN] at call time so a
    rotation does not require a server restart. [~clock] bounds the request by
    [timeout_sec] (default {!Slack_rest_client.default_http_timeout_sec}). *)

val edit_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  channel_id:string ->
  message_id:string ->
  content:string ->
  unit ->
  (unit, send_error) result
(** Patch a prior message via [chat.update]. Used by the in-process gateway to
    project keeper streaming snapshots into one edited reply. [~clock] bounds
    the request by [timeout_sec]. *)

type reaction_error =
  | Reaction_missing_token
  | Reaction_failed of Slack_rest_client.add_reaction_error

val pp_reaction_error : Format.formatter -> reaction_error -> unit

val add_reaction :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:string ->
  timestamp:string ->
  name:Slack_rest_client.reaction_name ->
  unit ->
  (Slack_rest_client.reaction_outcome, reaction_error) result
(** {!Slack_rest_client.add_reaction} with the bot token read at call time.
    [Reaction_missing_token] also covers a disabled Slack connector, which
    has no token to give. *)
