(** Env_config_discord — Discord connector config and credential accessors.

    Centralizes the Discord connector enable state and bot token resolution at
    the config boundary so every Discord surface observes identical precedence
    and trim semantics. Mirrors {!Env_config_slack}. *)

open Env_config_core

module Switch = Connector_config.Switch (struct
    let name = "Discord"
    let section = "discord"
  end)

include Switch

include
  Connector_config.Token
    (Switch)
    (struct
      let from_environment () = Sys.getenv_opt "DISCORD_BOT_TOKEN"
    end)

let download_deadline_store_name = "MASC_DISCORD_FILE_DOWNLOAD_DEADLINE_SEC"
let download_deadline_toml_key = Runtime_toml_namespace.path Discord_files "download_deadline_sec"

let download_deadline_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float download_deadline_toml_key)
    download_deadline_store_name
;;

let upload_timeout_store_name = "MASC_DISCORD_FILE_UPLOAD_TIMEOUT_SEC"
let upload_timeout_toml_key = Runtime_toml_namespace.path Discord_files "upload_timeout_sec"

let upload_timeout_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float upload_timeout_toml_key)
    upload_timeout_store_name
;;
