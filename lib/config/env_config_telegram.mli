(** Env_config_telegram — Telegram connector config and credential accessors.

    Token resolution precedence:
    1. Saved [0o600] credential file ([<base>/.masc/connectors/telegram/credentials.toml]),
       installed into memory at boot and updated live on Admin POST/DELETE so
       rotating credentials from the UI takes effect even when [TELEGRAM_BOT_TOKEN]
       is inherited from the process environment.
    2. Process environment variable / boot override [TELEGRAM_BOT_TOKEN] when the
       saved file is absent.
    3. [None] when neither is set or non-blank.

    Disabled or invalid configuration suppresses {!bot_token_opt} ([None]) even
    when a token is configured, while {!credential_source} continues to report
    the underlying provenance honestly. *)

type connector_state = Connector_config.state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

type credential_source =
  [ `File
  | `Env
  | `None
  ]

val connector_state : unit -> connector_state

val is_enabled : unit -> bool
(** [true] iff {!connector_state} is [Enabled]. *)

val configure_connector : connector_state -> unit
(** Installed from the resolved [runtime.toml] during server bootstrap, before
    the gateway starts, and updated live on hot-toggle. A workspace file
    without [telegram.enabled] takes the value this build's config/runtime.toml
    holds. *)

val unavailable_reason_of_state : connector_state -> string option
(** Describe a captured state without reading the live toggle again. *)

val unavailable_reason : unit -> string option
(** Operator-facing configuration reason, without credential values. *)

val configure_file_token : string option -> unit
(** Install or clear the in-memory token loaded from the protected [0o600]
    Telegram credentials file. Blank strings are normalized to [None]. *)

val credential_source : unit -> credential_source
(** Underlying provenance of the Telegram bot token ([`File], [`Env], or [`None]). *)

val credential_source_to_string : credential_source -> string
(** Wire spelling: ["file"], ["env"], or ["none"]. *)

(** Resolved Telegram bot credential at the config boundary. Returns [None] when
    the connector is disabled or invalid. *)
val bot_token_opt : unit -> string option

(** The bindings file and its audit log under
    [<base-path>/.masc/connectors/telegram/]. *)
val binding_store_path : unit -> string
val binding_audit_path : unit -> string
