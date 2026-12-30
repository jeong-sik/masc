(** Connector wire codecs: the gateways, their bindings, and the names behind their ids. *)

val connector_unbind_path : connector:string -> string

type connector_name_scope = Channel_names | Server_names | Person_names

val connector_names_path : connector:string -> scope:connector_name_scope -> string

val connectors_path : string

val connector_bind_path : connector:string -> string
(** [POST /api/v1/gate/connector/bind?name=<connector>]. *)

type connector_connection =
  | Connector_connected
  | Connector_connected_unavailable
  | Connector_disconnected
  | Connector_offline
  | Connector_stale

(** What a binding row covers: one channel, or every channel of a Discord
    server. *)
type binding_target =
  | Channel_target of string
  | Server_target of string

val binding_target_id : binding_target -> string
(** The channel or server id, whichever the row covers. *)

val equal_binding_target : binding_target -> binding_target -> bool
(** A channel and a server with the same id are different targets. *)

(** What a row does with a message that does not start a turn: wake the Keeper,
    record it as conversation the Keeper reads when asked, or drop it. *)
type unmentioned_stance =
  | Unmentioned_wake
  | Unmentioned_passive
  | Unmentioned_ignore

type binding_stance = {
  trigger : string option;
      (** [None] when the row inherits the connector's trigger policy. *)
  unmentioned : unmentioned_stance;
}

type connector_binding = {
  target : binding_target;
  keeper_name : string;
  stance : binding_stance option;
      (** Only a connector that keeps stances (Discord) reports one. *)
}

type connector_bindings =
  | Bindings_read of connector_binding list
  | Bindings_unreadable of string
      (** The server could not read the binding store; the string is its
          reason. An unreadable store is not an unbound connector. *)

(** The gateway socket's phase, as the Discord and Slack connectors report it.
    Slack never reports identifying or resuming. *)
type gateway_state =
  | Gateway_disconnected
  | Gateway_awaiting_hello
  | Gateway_identifying
  | Gateway_resuming
  | Gateway_connected
  | Gateway_reconnect_pending
  | Gateway_failed

type directory_state =
  | Directory_not_started
  | Directory_refreshing
  | Directory_complete
  | Directory_partial

type server_directory = {
  bot_user_name : string option;
  guild_count : int;
  directory_state : directory_state;
  authentication_failed : string list;
      (** Directory read scopes the token was rejected for. *)
  permission_denied : string list;
  directory_errors : string list;
}
(** What the Discord connector knows about its servers. *)

type connector_config_state =
  | Config_enabled
  | Config_disabled
  | Config_invalid of string
(** Whether a connector's runtime configuration admits running: distinct from
    [error], which carries runtime, binding-store, and Keeper-app faults. *)

type connector_gateway = {
  gateway_state : gateway_state;
  bot_token_present : bool option;
      (** [None] for a connector whose sockets are the Keepers' own apps
          (Slack): each app holds its own token. *)
  config_state : connector_config_state;
  trigger_policy : string;  (** As configured, e.g. [mention_only]. *)
  last_ready_at : string option;  (** [None] for Slack, as for its token. *)
  server_directory : server_directory option;  (** Discord only. *)
}

type connector_row = {
  connector_id : string;
  display_name : string;
  connection : connector_connection;
  enabled : bool;
  config_state : connector_config_state;
  error : string option;
  configured_bindings : connector_bindings option;
      (** [None] for a connector that keeps no binding rows (Slack: each
          Keeper speaks through its own app). *)
  gateway : connector_gateway option;
      (** [None] for a connector without a gateway socket. *)
}

val decode_connectors : Yojson.Safe.t -> (connector_row list, string) result
(** A binding row without a non-blank [channel_id] and [keeper_name] fails the
    whole decode, so the listed bindings and their count never disagree.
    A connector that sends [configured_targets] (Discord) is read from it,
    server rows and stances included; any other from [configured_bindings]. *)

val unmentioned_to_wire : unmentioned_stance -> string
(** The word the server reads for [unmentioned]: [wake], [passive] or
    [ignore]. *)

(** What the operator asked a bind to set. A field left [None] is not sent, so
    the server applies its default: the connector's trigger policy, and
    [wake]. *)
type bind_stance = {
  requested_trigger : string option;
  requested_unmentioned : unmentioned_stance option;
}

val no_bind_stance : bind_stance

type binding_change = Bind of bind_stance | Unbind

type binding_observation =
  | Binding_as_written
  | Binding_now_different
  | Binding_read_unconfirmed

val decode_binding_change :
  connector:string -> target:binding_target -> keeper_name:string -> change:binding_change ->
  Yojson.Safe.t -> (binding_observation, string) result
(** A successful result identifies the committed operation. Its value
    describes the independent read of the persisted bindings afterwards. *)

val encode_connector_bind :
  target:binding_target ->
  keeper_name:string ->
  stance:bind_stance ->
  Yojson.Safe.t
(** Body for {!connector_bind_path}: the row to bind and the Keeper that
    answers it. A channel with no stance sends [channel_id], which every
    connector reads; anything else sends [target_kind] and [target_id], which
    only Discord accepts. *)

val encode_connector_unbind :
  target:binding_target -> keeper_name:string -> Yojson.Safe.t
(** Body for {!connector_unbind_path}: the row to remove and the Keeper that
    must still own it. *)

type connector_name_mapping = {
  id : string;
  name : string;
}

type connector_names_page = {
  connector_id : string;
  kind : connector_name_scope;
  total : int;
  has_more : bool;
  mappings : connector_name_mapping list;
}

val decode_connector_names_page :
  scope:connector_name_scope ->
  Yojson.Safe.t ->
  (connector_names_page, string) result
