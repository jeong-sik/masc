(** Server_connector_credentials — protected [0o600] credential store and
    boot-time connector policy loader for Discord, Telegram, iMessage, and the
    Slack shared bot.

    Credentials are NEVER written into [runtime.toml]. Instead they live in
    server-only [0o600] TOML files inside [0o700] directories under
    [<base>/.masc/connectors/<connector>/]:
    - Discord: [<base>/.masc/connectors/discord/credentials.toml] ([bot_token])
    - Telegram: [<base>/.masc/connectors/telegram/credentials.toml] ([bot_token])
    - Slack shared bot: [<base>/.masc/connectors/slack/shared_credentials.toml]
      ([app_token], [bot_token])

    Precedence: a saved [0o600] credential file takes precedence over process
    environment variables when present, so rotating credentials from the UI
    takes effect immediately without restarting the server. Deleting the file
    clears the in-memory file token and falls back to process env or [None]. *)

val discord_credentials_file : base_path:string -> string
val telegram_credentials_file : base_path:string -> string
val slack_shared_credentials_file : base_path:string -> string

(** Outcome stage when an atomic credential write fails.
    - [Write_before_rename]: the target file was NOT replaced on disk and the
      in-memory token cache was NOT modified.
    - [Write_after_rename]: the target file WAS atomically replaced on disk and
      the in-memory token cache was updated to match; only post-rename
      parent-directory sync failed. Callers should converge live gateways
      before reporting the error. *)
type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

val write_error_to_string : write_error -> string

type slack_shared_tokens = {
  app_token : string;
  bot_token : string;
}

val read_discord_bot_token : base_path:string -> (string option, string) result
(** Read the Discord bot token from {!discord_credentials_file}. Returns
    [Ok None] when absent, [Ok (Some token)] when valid, or [Error detail]
    without echoing any token content when unreadable or malformed. *)

val write_discord_bot_token :
  base_path:string -> bot_token:string -> (unit, write_error) result
(** Atomically write [bot_token] to {!discord_credentials_file} with [0o600]
    permissions and update {!Env_config_discord.configure_file_token}. *)

val delete_discord_bot_token : base_path:string -> (bool, string) result
(** Remove {!discord_credentials_file} (ignoring [ENOENT]) and clear
    {!Env_config_discord.configure_file_token}. Returns [Ok true] if a file
    was removed, [Ok false] if already absent. *)

val read_telegram_bot_token : base_path:string -> (string option, string) result
val write_telegram_bot_token :
  base_path:string -> bot_token:string -> (unit, write_error) result
val delete_telegram_bot_token : base_path:string -> (bool, string) result

val read_slack_shared_tokens :
  base_path:string -> (slack_shared_tokens option, string) result
val write_slack_shared_tokens :
  base_path:string ->
  app_token:string ->
  bot_token:string ->
  (unit, write_error) result
val delete_slack_shared_tokens : base_path:string -> (bool, string) result

(** Typed boot-time loader errors for [[discord]], [[telegram]], and
    [[imessage]] sections of [runtime.toml]. Never echo raw TOML source. *)
type connector_config_error =
  | Unreadable of string
  | Invalid_toml of string
  | Invalid_field of {
      path : string;
      field : string;
      detail : string;
    }

val connector_config_error_to_string : connector_config_error -> string

val resolve_enabled_flag :
  path:string ->
  namespace:Runtime_toml_namespace.t ->
  Otoml.t option ->
  (bool, connector_config_error) result
(** A connector's [enabled]: the workspace file's value, or the value this
    build's config/runtime.toml holds when the file leaves the key out or
    there is no file ([None]). Boot and the dashboard's live reload both read
    it here. A value that is not a boolean is [Invalid_field]. *)

val load_discord_enabled :
  path:string -> (Env_config_discord.connector_state, connector_config_error) result

val load_telegram_enabled :
  path:string -> (Env_config_telegram.connector_state, connector_config_error) result

val parse_imessage_runtime_config :
  Otoml.t -> (Env_config_imessage.runtime_config, string) result
(** Decode [[imessage]] runtime configuration fields ([reply_mode],
    [poll_interval_sec], [chat_db_path], [self_chat_guid], [cursor_path]) from
    a parsed [runtime.toml] document. Validates [reply_mode] and
    [poll_interval_sec] ([0.5..300.0]) fail-closed. *)

val load_imessage_config :
  path:string ->
  (Env_config_imessage.connector_state * Env_config_imessage.runtime_config,
   connector_config_error) result

val configure_all : base_path:string -> config_root:string -> unit
(** Boot-time wiring called right after {!Server_slack_connector_config.configure}:
    loads [0o600] credential files for Discord, Telegram, and Slack shared bot,
    plus [[discord] enabled], [[telegram] enabled], and [[imessage]] config
    from [<config_root>/runtime.toml] into the respective [Env_config_*] modules. *)
