(** Channel_gate_connector -- connector interface and registry.

    Defines the module type that every connector must satisfy
    and provides a name-based registry for dispatch.

    This module does not know about any specific connector (Discord,
    OpenClaw, etc.).  Concrete connectors register themselves at
    startup via {!register}, or {!register_rows} when they keep binding
    rows.

    Relationship to other modules:
    - {!Channel_gate} handles message routing (inbound/outbound).
    - {!Channel_gate_connector} handles connector state (status/bind/unbind).
    @since 2.260.0 *)

(** Common connector ready status info. *)
type ready_info = {
  ready_bot_user_id : string;
  ready_at : string;
}

(** What a gateway socket reports. Slack has no [Gateway_identifying] or
    [Gateway_resuming]. *)
type gateway_state =
  | Gateway_disconnected
  | Gateway_awaiting_hello
  | Gateway_identifying
  | Gateway_resuming
  | Gateway_connected
  | Gateway_reconnect_pending
  | Gateway_failed

type directory_phase =
  | Directory_not_started
  | Directory_refreshing
  | Directory_complete
  | Directory_partial

(** A connector that lists the servers it sits in. [bot_user_name] is [None]
    until the transport has said who the bot is. *)
type directory = {
  phase : directory_phase;
  bot_user_name : string option;
  guild_count : int;
  server_count : int;
  channel_count : int;
  person_count : int;
  authentication_failed : string list;
  permission_denied : string list;
  errors : string list;
  updated_at : string option;
}

(** Slack's per-app status rows (RFC a-keeper-has-its-own-slack-app §3.9):
    one row per Keeper app file. *)
type slack_app_phase =
  | Slack_app_verifying
  | Slack_app_open
  | Slack_app_closed
  | Slack_app_refused

type slack_app_row = {
  keeper_name : string;
  phase : slack_app_phase;
  connected : bool;
  gateway_state : gateway_state;
  bot_user_id : string option;
  bot_name : string option;
  workspace_id : string option;
  workspace_name : string option;
  error : string option;
  granted_scopes : string list option;
      (** The scopes Slack named for the app's bot token when it last opened;
          [None] when it has not opened or the answer had no
          [x-oauth-scopes] header. *)
}

type slack_apps_status = {
  apps : slack_app_row list;
  stray_files : string list;
  folder_error : string option;
}

(** Whether a connector's runtime configuration admits its transport.
    Distinct from [enabled : bool]: a switched-off connector and a broken
    configuration both keep the gateway down, but only [Config_disabled] is
    the operator's choice. [Config_invalid] carries the operator-facing
    reason (invalid [runtime.toml] section, rejected trigger policy, or
    gateway bootstrap failure). *)
type config_state =
  | Config_enabled
  | Config_disabled
  | Config_invalid of string

val config_state_of_switch : ?startup_error:string -> Connector_config.state -> config_state
(** The switch of runtime.toml. A recorded startup error makes it
    [Config_invalid], since it is why no gateway runs. *)

(** The one bot socket of a connector (Discord). [last_ready_at] is [None]
    until the transport has been ready once, and keeps its value across
    reconnects. *)
type bot_socket = {
  bot_token_present : bool;
  last_ready_at : string option;
  directory : directory option;
}

(** Who holds the gateway's sockets: one server bot (Discord), or each
    Keeper's own app (Slack). *)
type sockets =
  | Bot_socket of bot_socket
  | Keeper_app_sockets of slack_apps_status

(** A connector with a gateway socket (Slack, Discord). [enabled] is the
    operator's enable switch ([[slack] enabled], [[discord] enabled]): [false]
    when it is off or unreadable. [config_state] keeps [Disabled] apart from
    [Invalid_configuration] and gateway startup rejections, so it can be
    [Config_invalid] while [enabled] is [true]. [trigger_policy] is the
    connector's own spelling of its policy. *)
type gateway = {
  state : gateway_state;
  enabled : bool;
  config_state : config_state;
  trigger_policy : string;
  sockets : sockets;
}

type target_kind =
  | Channel_target
  | Server_target

type unmentioned =
  | Unmentioned_ignore
  | Unmentioned_passive
  | Unmentioned_wake

(** [trigger] is [None] when the row inherits the connector's trigger policy. *)
type stance = {
  trigger : string option;
  unmentioned : unmentioned;
}

(** A binding row. [stance] is [None] for the channel-only rows every
    connector shares. *)
type bound_target = {
  kind : target_kind;
  id : string;
  keeper_name : string;
  stance : stance option;
}

(** A row of a connector that keeps a stance for every row (Discord). *)
type stanced_target = {
  row_kind : target_kind;
  row_id : string;
  row_keeper_name : string;
  row_stance : stance;
}

(** The rows a connector keeps in place of, or as, the channel rows of
    [binding_read]. *)
type target_rows =
  | Channel_rows
      (** Only the channel rows. *)
  | Stanced_rows of stanced_target list
      (** Every row with its stance (Discord), in place of the channel rows;
          empty when the binding store cannot be read. *)

type bindings =
  | Bindings_read of bound_target list
  | Bindings_unreadable of string

(** Provenance of a connector's bot credential. *)
type credential_source =
  | Credential_file
  | Credential_env
  | Credential_none

type imessage_poll_state =
  | Imessage_not_started
  | Imessage_polling
  | Imessage_degraded

type imessage_reply_mode =
  | Imessage_self_chat
  | Imessage_source_chat

(** What is known of the chat with oneself, which a reply goes to in self-chat
    mode. Its handle names a person, so it stays inside the server. *)
type imessage_self_chat =
  | Self_chat_not_looked_up
      (** Nobody has looked for it: the gateway has not started. *)
  | Self_chat_known  (** Configured, or found in chat.db. *)
  | Self_chat_absent  (** Messages.app holds no such chat. *)
  | Self_chat_unreadable of string
      (** The look into chat.db failed; carries the reason. *)

(** Redacted iMessage configuration values exposed by the connector descriptor. *)
type imessage_config = {
  reply_mode : string;
  poll_interval_sec : Env_config_imessage.Poll_interval.t option;
      (** [None] when the setting is refused; the connector does not start. *)
  chat_db_path : string;
  self_chat_guid : string;
  self_chat_guid_configured : bool;
  cursor_path : string;
}

(** Live iMessage poll and reply-mode diagnostics. *)
type imessage_status = {
  poll_state : imessage_poll_state;
  reply_mode : imessage_reply_mode;
  self_chat : imessage_self_chat;
  cursor_rowid : int;
  chat_db_readable : bool;
}

(** The two runtime shapes carry their own configuration state. REST and
    GraphQL project it from the same observation without rereading settings. *)
type runtime =
  | Gateway of gateway
  | Polling of config_state

type snapshot = {
  available : bool;
  connected : bool;
  stale : bool;
  error : string;
  updated_at : string;
  bot_token_present : bool option;
  credential_source : credential_source option;
  imessage : imessage_status option;
  imessage_config : imessage_config option;
  runtime : runtime;
  details : (string * Yojson.Safe.t) list;
}
(** One immutable observation of a connector's transport. [runtime] is the
    typed part the wire projection reads; the projection writes its JSON
    fields, so a connector does not repeat them in [details], which holds the
    transport-specific ones. *)

(** The binding rows of a connector that keeps them ({!ROWS}), read together
    with its {!snapshot}. A binding read error remains explicit, even though
    its wire projection displays an empty binding list. *)
type rows = {
  binding_read : (Channel_gate_binding_store.binding list, string) result;
  target_rows : target_rows;
  binding_store_path : string;
  audit_path : string;
  recent_audit : Yojson.Safe.t list;
}

val gateway : snapshot -> gateway option
val config_state : snapshot -> config_state
val enabled : snapshot -> bool
(** A running gateway can report a rejected startup while its switch is on. *)

type connection =
  | Connected
  | Connected_unavailable
      (** The transport is up but the connector cannot do its job. *)
  | Disconnected
  | Offline
  | Stale

val connection : available:bool -> connected:bool -> stale:bool -> connection
(** Not available is [Offline], or [Connected_unavailable] when the transport
    is live. Otherwise a stale liveness source is [Stale], else [Connected] or
    [Disconnected]. *)

val bindings : rows -> bindings
(** The rows of one reading: Discord's stanced rows, or the channel rows
    without a stance. An unreadable channel store makes the reading
    unreadable with its error. *)

val snapshot_status_json : channel:string -> ?rows:rows -> snapshot -> Yojson.Safe.t
(** Pure projection. Without [rows] the JSON has no binding fields. *)

(** {1 Connector Module Types} *)

(** Every connector: its identity and its transport. *)
module type STATUS = sig
  val connector_id : string
  (** Unique identifier for this connector (e.g. "discord", "openclaw"). *)

  val display_name : string
  (** Human-readable name (e.g. "Discord", "OpenClaw"). *)

  val channel : string
  (** Channel identifier used in gate message routing. *)

  val snapshot : unit -> snapshot
  (** Read the transport observation once. *)

  val status_json : unit -> Yojson.Safe.t
  (** Runtime status for this connector, with its rows when it keeps them. *)

  val connected : unit -> bool
  (** Whether the connector's transport is currently believed live.
      Recomputed per call from the connector's own liveness source
      (status file staleness, in-process gateway state). *)
end

(** A connector that routes by binding rows (Discord, Telegram, iMessage). *)
module type ROWS = sig
  include STATUS

  val read : ?audit_limit:int -> unit -> snapshot * rows
  (** Read transport and binding observations once. *)

  val bind :
    channel_id:string ->
    keeper_name:string ->
    actor_name:string ->
    (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
  (** Create or update a channel-to-keeper binding. *)

  val unbind :
    channel_id:string ->
    actor_name:string ->
    (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
  (** Remove a channel-to-keeper binding. A channel without one is
      [Binding_missing], and no audit row is written for it. *)

  val unbind_if_keeper :
    channel_id:string ->
    expected_keeper_name:string ->
    actor_name:string ->
    (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
  (** Remove only if the channel is still owned by [expected_keeper_name].
      Another owner is [Binding_owner_changed], and nothing is written. *)

  val bound_channels :
    keeper_name:string ->
    (string list, Channel_gate_binding_store.binding_store_error) result
  (** Channel ids currently bound to [keeper_name], freshly read from
      the connector's binding store on each call (no cached state).
      Sorted by channel id. Binding-store failure is distinct from an
      unbound keeper. *)
end

(** {1 Connector status vocabulary} *)

val connection_label : connection -> string
(** The value connectors put in the [status] field of {!STATUS.status_json}:
    ["offline"] for [Offline] and [Connected_unavailable], ["stale"],
    ["connected"] or ["disconnected"]. *)

(** {1 Registry} *)

val register : (module STATUS) -> unit
(** Register a connector that keeps no binding rows. Replaces any existing
    connector with the same [connector_id] in the status registry, and
    removes it from the rows registry. Call at server startup. Registry
    mutation is serialized internally. *)

val register_rows : (module ROWS) -> unit
(** Register a connector in both registries. Replaces any existing connector
    with the same [connector_id]. *)

val find : string -> (module STATUS) option
(** [find name] returns the connector registered under [name], if any.
    Registry lookup is serialized internally. *)

val find_rows : string -> (module ROWS) option
(** The connector registered under [name] when it keeps binding rows. *)

val all : unit -> (module STATUS) list
(** Snapshot of all registered connectors, in unspecified order. *)

val all_rows : unit -> (module ROWS) list
(** Snapshot of the connectors that keep binding rows, in unspecified order. *)

(** One connector read once: its transport, and its rows when it keeps
    them. *)
type reading = {
  connector_id : string;
  display_name : string;
  channel : string;
  snapshot : snapshot;
  rows : rows option;
}

val read_connector : ?audit_limit:int -> (module STATUS) -> reading
(** Through the rows registry when the connector is in it. *)

val reading_status_json : reading -> Yojson.Safe.t
