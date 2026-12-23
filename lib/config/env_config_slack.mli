(** Env_config_slack — Slack connector config accessors.

    Config-boundary reads for the in-process Slack connector. Slack has no
    server-wide credentials: each Keeper's own app keeps its tokens in its
    app file ({!Slack_apps.app_file}). *)

type connector_state = Connector_config.state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

val connector_state : unit -> connector_state

val is_enabled : unit -> bool
(** [true] iff {!connector_state} is [Enabled]. *)

(** Installed from the resolved runtime.toml during server bootstrap, before
    any connector starts. A workspace file without [slack.enabled] takes the
    value this build's config/runtime.toml holds. *)
val configure_connector : connector_state -> unit

(** Operator-facing configuration reason, without credential values. *)
val unavailable_reason : unit -> string option

val ping_interval_store_name : string
val ping_interval_toml_key : string

(** Seconds between WebSocket Pings on each Socket Mode connection, from
    [slack.ping_interval_sec] in runtime.toml (more than zero). A ping interval
    with no frame from Slack makes the app reconnect. *)
val ping_interval_sec : unit -> float

val reconnect_first_wait_store_name : string
val reconnect_first_wait_toml_key : string

(** Seconds before a Slack Socket Mode connection is opened again the first
    time, from [slack_socket.reconnect_first_wait_sec] in runtime.toml (more
    than zero). Each wait after that doubles, up to
    {!reconnect_max_wait_sec}. *)
val reconnect_first_wait_sec : unit -> float

val reconnect_max_wait_store_name : string
val reconnect_max_wait_toml_key : string

(** Seconds the longest reconnect wait may be, from
    [slack_socket.reconnect_max_wait_sec] in runtime.toml (more than zero). *)
val reconnect_max_wait_sec : unit -> float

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

val read_before_ack_store_name : string
val read_before_ack_toml_key : string

(** Seconds Slack reads may take before the event they are for is
    acknowledged, from [slack_events.read_before_ack_sec] in runtime.toml
    (more than zero, at most 3). All of a reaction's reads share it; a
    message's writer read and channel-name read each get it, one after the
    other. Slack sends an event again when no acknowledgement comes in 3
    seconds. *)
val read_before_ack_sec : unit -> float

val user_info_ttl_store_name : string
val user_info_ttl_toml_key : string

(** Seconds a [users.info] answer (a Slack user's name, workspace and bot
    flag) is reused, from [slack_caches.user_info_ttl_sec] in runtime.toml
    (more than zero). *)
val user_info_ttl_sec : unit -> float

val user_info_failure_ttl_store_name : string
val user_info_failure_ttl_toml_key : string

(** Seconds a failed [users.info] answer is kept, from
    [slack_caches.user_info_failure_ttl_sec] in runtime.toml (more than
    zero). Names in text and mentions are not asked for again until then;
    {!Slack_user_directory.user_info} asks again at once. *)
val user_info_failure_ttl_sec : unit -> float

val context_max_entries_store_name : string
val context_max_entries_toml_key : string

(** How many viewing contexts are kept for all Slack apps together, from
    [slack_caches.context_max_entries] in runtime.toml (at least one). Past
    this many, the one used longest ago is dropped. *)
val context_max_entries : unit -> int
