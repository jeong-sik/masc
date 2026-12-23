(** Env_config_discord — Discord connector config and credential accessors.

    Config-boundary reads for every Discord surface.

    Token resolution precedence:
    1. Saved [0o600] credential file ([<base>/.masc/connectors/discord/credentials.toml]),
       installed into memory at boot and updated live on Admin POST/DELETE so
       rotating credentials from the UI takes effect even when [DISCORD_BOT_TOKEN]
       is inherited from the process environment.
    2. Process environment variable [DISCORD_BOT_TOKEN] when the saved file is absent.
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
    without [discord.enabled] takes the value this build's config/runtime.toml
    holds. *)

val unavailable_reason : unit -> string option
(** Operator-facing configuration reason, without credential values. *)

val configure_file_token : string option -> unit
(** Install or clear the in-memory token loaded from the protected [0o600]
    Discord credentials file. Blank strings are normalized to [None]. *)

val credential_source : unit -> credential_source
(** Underlying provenance of the Discord bot token ([`File], [`Env], or [`None]). *)

val credential_source_to_string : credential_source -> string
(** Wire spelling: ["file"], ["env"], or ["none"]. *)

val bot_token_opt : unit -> string option
(** Resolved Discord bot token for REST and gateway auth. Returns [None] when
    the connector is disabled/invalid or when neither the protected file nor
    [DISCORD_BOT_TOKEN] provides a non-blank token. *)

val download_deadline_store_name : string
val download_deadline_toml_key : string

(** Seconds all the files of one message that starts a turn may take to be
    found and downloaded, from [discord_files.download_deadline_sec] in
    runtime.toml (more than zero). *)
val download_deadline_sec : unit -> float

val upload_timeout_store_name : string
val upload_timeout_toml_key : string

(** Seconds each multipart Create Message request may take, from
    [discord_files.upload_timeout_sec] in runtime.toml (more than zero). *)
val upload_timeout_sec : unit -> float
