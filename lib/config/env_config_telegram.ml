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

let unavailable_reason_of_state = function
  | Enabled -> None
  | Disabled -> Some "Telegram connector disabled by [telegram] enabled=false"
  | Invalid_configuration detail -> Some detail
;;

let unavailable_reason () = unavailable_reason_of_state (connector_state ())

let configure_file_token value = Atomic.set file_token (Env_config_core.trim_opt value)

let credential_source_to_string = function
  | `File -> "file"
  | `Env -> "env"
  | `None -> "none"
;;

let raw_token_with_source () =
  match Atomic.get file_token with
  | Some token -> Some token, `File
  | None ->
    (match Env_config_core.raw_value_opt "TELEGRAM_BOT_TOKEN" |> Env_config_core.trim_opt with
     | Some token -> Some token, `Env
     | None -> None, `None)
;;

let credential_source () = snd (raw_token_with_source ())

let bot_token_opt () =
  match connector_state () with
  | Enabled -> fst (raw_token_with_source ())
  | Disabled | Invalid_configuration _ -> None
;;

let configured_path names ~filename =
  match List.find_map (fun name ->
    Env_config_core.raw_value_opt name |> Env_config_core.trim_opt) names with
  | Some raw -> Env_config_core.resolve_against_base_path raw
  | None ->
    Filename.concat
      (Common.connector_state_dir_of_base
         ~base_path:(Env_config_core.base_path ()) Common.Connector_telegram)
      filename

let binding_store_path () =
  configured_path ["TELEGRAM_BINDING_STORE_PATH"; "MASC_TELEGRAM_BINDING_STORE_PATH"]
    ~filename:Common.connector_bindings_filename

let binding_audit_path () =
  configured_path ["TELEGRAM_BINDING_AUDIT_PATH"; "MASC_TELEGRAM_BINDING_AUDIT_PATH"]
    ~filename:Common.connector_binding_audit_filename
