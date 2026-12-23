module Switch = Connector_config.Switch (struct
    let name = "Telegram"
    let section = "telegram"
  end)

include Switch

include
  Connector_config.Token
    (Switch)
    (struct
      let from_environment () = Env_config_core.raw_value_opt "TELEGRAM_BOT_TOKEN"
    end)

let telegram_path ~filename () =
  Filename.concat
    (Common.connector_state_dir_of_base
       ~base_path:(Env_config_core.base_path ()) Common.Connector_telegram)
    filename

let binding_store_path = telegram_path ~filename:Common.connector_bindings_filename
let binding_audit_path = telegram_path ~filename:Common.connector_binding_audit_filename
