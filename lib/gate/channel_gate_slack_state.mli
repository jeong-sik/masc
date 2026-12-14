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
  | Keeper_app_binding of { team_id : string }
      (** No row: the Keeper's own app received it, in workspace [team_id]
          (RFC a-keeper-has-its-own-slack-app §3.4). The rows never resolve
          to it. *)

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

(** How a Keeper reaches Slack, decided from its {!Slack_apps} entry and,
    only when {!Slack_app.Shared_rows}, the binding stores (RFC
    a-keeper-has-its-own-slack-app §3.6). *)
type reach =
  | Through_rows of {
      channels : string list;
      direct_messages : string list;
      app_not_started : Slack_app.not_started option;
          (** Set when an app file existed for this Keeper at startup but did
              not start, so a missing-binding tool error can explain why. *)
    }
  | Through_own_app of { team_id : string }
  | Unreachable of Slack_app.unreachable

val of_keeper :
  ?read_direct_messages:bool ->
  keeper_name:string ->
  unit ->
  (reach, Channel_gate_binding_store.binding_store_error) result
(** Binding files are read only for a {!Slack_app.Shared_rows} Keeper. Passing
    [~read_direct_messages:false] skips [direct_messages.json] (and returns
    [direct_messages = []]) so a corrupt DM file never blocks a channel-row
    post or reaction. *)

val read_bindings_result :
  unit ->
  (Channel_gate_binding_store.binding list,
   Channel_gate_binding_store.binding_store_error) result
(** All bindings in the store. The socket gateway resolves per channel; the
    slack-lane poll fiber iterates the whole list to know what to collect. *)

val record_ready : bot_user_id:string -> unit
(** Called by the in-process gateway once [auth.test] returns the bot user id.
    Stores the bot identity that {!status_json} reports as [bot_user_id] /
    [last_ready_at]. *)

val record_workspace_id : string -> unit
(** Record the Slack team/workspace ID returned by [auth.test]. *)

val clear_workspace_id : unit -> unit

val record_startup_error : string -> unit
val clear_startup_error : unit -> unit
(** Record/clear a fail-closed gateway bootstrap error. [status_json] exposes a
    recorded error as [status = "unhealthy"] instead of presenting an invalid
    configuration as an ordinary disconnected connector. *)

(** Why the connector cannot do its job. Closed sum: the config boundary
    reports the connector disabled or misconfigured ([Connector_unavailable]
    carries its operator-facing reason), or one of the shared app's two
    tokens is set and the other is unset or blank. *)
type credential_error =
  | Connector_unavailable of string
  | Missing_app_token  (** [SLACK_BOT_TOKEN] is set, [SLACK_APP_TOKEN] is not. *)
  | Missing_bot_token  (** [SLACK_APP_TOKEN] is set, [SLACK_BOT_TOKEN] is not. *)

(** The shared app's credentials. A server that sets neither token does not
    use the shared app, perhaps running Keeper apps only; that reports no
    error. *)
type credentials =
  | Shared_app_unused
  | Credentials_ready
  | Credential_error of credential_error

val credentials_of_tokens :
  app_token:string option -> bot_token:string option -> credentials
(** The verdict on the shared tokens the caller read from the config
    boundary, so a caller that starts from a token judges that same token.
    The connector's own availability is read at call time. The same verdict
    feeds {!status_json}, where only [Credential_error] is folded into the
    [error] field. *)

val credential_error_message : credential_error -> string
(** Operator-facing message for one verdict. Total; never blank. *)
