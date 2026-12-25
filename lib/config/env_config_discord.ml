(** Env_config_discord — Discord connector config and credential accessors.

    Centralizes the Discord connector enable state and bot token resolution at
    the config boundary so every Discord surface observes identical precedence
    and trim semantics. Mirrors {!Env_config_slack}. *)

open Env_config_core

type connector_state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

type credential_source =
  [ `File
  | `Env
  | `None
  ]

let state = Atomic.make Enabled
let file_token : string option Atomic.t = Atomic.make None

let connector_state () = Atomic.get state

let is_enabled () =
  match connector_state () with
  | Enabled -> true
  | Disabled | Invalid_configuration _ -> false
;;

let configure_connector value = Atomic.set state value

let unavailable_reason () =
  match connector_state () with
  | Enabled -> None
  | Disabled -> Some "Discord connector disabled by [discord] enabled=false"
  | Invalid_configuration detail -> Some detail
;;

let configure_file_token value = Atomic.set file_token (String_util.option_trim value)

let credential_source_to_string = function
  | `File -> "file"
  | `Env -> "env"
  | `None -> "none"
;;

let raw_token_with_source () =
  match Atomic.get file_token with
  | Some token -> Some token, `File
  | None ->
    (match Sys.getenv_opt "DISCORD_BOT_TOKEN" |> String_util.option_trim with
     | Some token -> Some token, `Env
     | None -> None, `None)
;;

let credential_source () = snd (raw_token_with_source ())

let bot_token_opt () =
  match connector_state () with
  | Enabled -> fst (raw_token_with_source ())
  | Disabled | Invalid_configuration _ -> None
;;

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
