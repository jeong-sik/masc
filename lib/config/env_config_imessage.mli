(** Env_config_imessage — iMessage connector config and env accessors.

    Config-boundary reads for the in-process iMessage connector. Each optional
    accessor returns [None] when unset or blank.

    Setting precedence (per field):
    1. Live [[imessage]] overrides loaded from [runtime.toml] at boot and updated
       atomically on Admin config saves / [config/patch] hot-reload.
    2. Process environment variable [MASC_IMESSAGE_*] via {!Env_setting.String_opt_knob}.
    3. Boot override store ({!Config_boot_overrides}) if present.
    4. Connector default.

    Every name lives here once. The four defects this connector shipped on
    2026-08-16 were all one shape — two readers of the same setting that agreed
    on no variable name (#28882) — and a single accessor is what stops that
    from being expressible. *)

type connector_state = Connector_config.state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

(** How often the gateway reads chat.db, in seconds. *)
module Poll_interval : sig
  type t = private float
  (** From {!min} to {!max}. *)

  val default : t
  val min : float
  val max : float

  val of_seconds : float -> (t, string) result
  (** The error says what the value must be, for a caller to put the name of
      the setting before it. *)
end

type runtime_config = {
  reply_mode : string option;
  poll_interval_sec : Poll_interval.t option;
  chat_db_path : string option;
  self_chat_guid : string option;
  cursor_path : string option;
}

val empty_runtime_config : runtime_config

val connector_state : unit -> connector_state

val is_enabled : unit -> bool
(** [true] iff {!connector_state} is [Enabled]. *)

val configure_connector : connector_state -> unit
(** Installed from the resolved [runtime.toml] during server bootstrap, before
    the gateway starts, and updated live on hot-toggle. A workspace file
    without [imessage.enabled] takes the value this build's config/runtime.toml
    holds. *)

val unavailable_reason_of_state : connector_state -> string option
(** Describe a captured state without reading the live toggle again. *)

val unavailable_reason : unit -> string option
(** Operator-facing configuration reason. *)

val configure_runtime_config : runtime_config -> unit
(** Atomically install live [[imessage]] overrides loaded from [runtime.toml].
    Blank strings are normalized to [None]. *)

val runtime_config : unit -> runtime_config
(** Current live [[imessage]] overrides installed from [runtime.toml]. *)

val chat_db_path_opt : unit -> string option
(** Explicit [imessage.chat_db_path] / [MASC_IMESSAGE_CHAT_DB_PATH] override,
    or [None] when using the default [$HOME/Library/Messages/chat.db]. *)

val chat_db_path : unit -> string
(** Where Messages.app's SQLite store is: {!chat_db_path_opt} when set,
    otherwise [$HOME/Library/Messages/chat.db]. The override exists so tests
    can read a fixture on a machine that has no Messages.app. Resolved here
    rather than in the connector because both halves — the override and the
    home-relative default — live at the config boundary. *)

val reply_mode_opt : unit -> string option
(** [imessage.reply_mode] / [MASC_IMESSAGE_REPLY_MODE] — raw value, parsed by
    {!Channel_gate_imessage_state.parse_reply_mode}. *)

val self_chat_guid_opt : unit -> string option
(** [imessage.self_chat_guid] / [MASC_IMESSAGE_SELF_CHAT_GUID] — explicit
    note-to-self chat handle. Absent ⇒ resolved from chat.db. *)

val poll_interval_sec : unit -> (Poll_interval.t, string) result
(** [imessage.poll_interval_sec] / [MASC_IMESSAGE_POLL_INTERVAL_SEC], or
    {!Poll_interval.default} when neither is set. An environment value that is
    not a number or out of range is an error, not the default. *)

val cursor_path_opt : unit -> string option
(** [imessage.cursor_path] / [MASC_IMESSAGE_CURSOR_PATH] — where the last
    delivered [message.ROWID] is kept. Absent ⇒ [.masc/connectors/imessage/cursor.json]
    under the base path. *)
