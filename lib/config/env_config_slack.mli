(** Env_config_slack — Slack connector config and credential accessors.

    Config-boundary reads for the in-process Slack connector.

    Shared-app token resolution precedence:
    1. Saved [0o600] shared credential file
       ([<base>/.masc/connectors/slack/shared_credentials.toml]), installed at
       boot and updated live on Admin POST/DELETE so rotating shared credentials
       from the UI takes effect even when [SLACK_APP_TOKEN]/[SLACK_BOT_TOKEN]
       are inherited from the process environment.
    2. Process environment variables [SLACK_APP_TOKEN] / [SLACK_BOT_TOKEN] when
       the saved shared credential file is absent.
    3. [None] when neither is set or non-blank.

    Disabled or invalid configuration suppresses {!app_token_opt} and
    {!bot_token_opt} ([None]) even when configured, while
    {!shared_credential_source} continues to report the underlying provenance
    honestly. *)

type connector_state =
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

(** Installed from the resolved runtime.toml during server bootstrap, before
    any connector starts. A workspace file without [slack.enabled] takes the
    value this build's config/runtime.toml holds. *)
val configure_connector : connector_state -> unit

(** Operator-facing configuration reason, without credential values. *)
val unavailable_reason : unit -> string option

(** Install or clear the in-memory shared Slack app credentials loaded from the
    protected [0o600] file as [(app_token, bot_token)]. Blank values clear both. *)
val configure_shared_file_tokens : (string * string) option -> unit

(** Underlying provenance of the shared Slack bot credentials ([`File], [`Env],
    or [`None]). *)
val shared_credential_source : unit -> credential_source

(** Wire spelling: ["file"], ["env"], or ["none"]. *)
val credential_source_to_string : credential_source -> string

(** Shared app-level token ([xapp-...]) for Socket Mode [apps.connections.open].
    Absent ⇒ the shared gateway does not start. *)
val app_token_opt : unit -> string option

(** Shared bot token ([xoxb-...]) for REST outbound and [auth.test]
    bot-identity resolution. *)
val bot_token_opt : unit -> string option

val ping_interval_store_name : string
val ping_interval_toml_key : string

(** Seconds between WebSocket Pings on each Socket Mode connection, from
    [slack_socket.ping_interval_sec] in runtime.toml (more than zero). A ping interval
    with no frame from Slack makes the app reconnect. *)
val ping_interval_sec : unit -> float

val download_deadline_store_name : string
val download_deadline_toml_key : string

(** Seconds all the files of one inbound Slack message may take to be
    described and downloaded, from [slack_files.download_deadline_sec] in
    runtime.toml (more than zero). A file still unread then is named as not
    read. *)
val download_deadline_sec : unit -> float

val upload_timeout_store_name : string
val upload_timeout_toml_key : string

(** Seconds each request of a Slack file upload may take, from
    [slack_files.upload_timeout_sec] in runtime.toml (more than zero). *)
val upload_timeout_sec : unit -> float

val poll_interval_min_sec : int
(** The shortest [slack.poll_interval_sec] the polling lane accepts. A shorter
    cadence spends Slack's [conversations.history] budget. The lane, the
    dashboard's save check and the settings schema all read it here. *)
