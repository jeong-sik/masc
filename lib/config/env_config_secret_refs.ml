(** Env_config_secret_refs — where the server reads 1Password references.

    All three keys sit in [one_password] ({!Runtime_toml_namespace.One_password}).
    They are Toml_only: the store names are the boot store's slots, and the
    process environment does not feed them. *)

open Env_config_core

let op_store_name = "MASC_ONE_PASSWORD_OP"
let op_toml_key = Runtime_toml_namespace.path One_password "op"
let op_path () = raw_value_opt op_store_name |> String_util.option_trim

let token_file_store_name = "MASC_ONE_PASSWORD_SERVICE_ACCOUNT_TOKEN_FILE"
let token_file_toml_key = Runtime_toml_namespace.path One_password "service_account_token_file"
let token_file () = raw_value_opt token_file_store_name |> String_util.option_trim

let read_timeout_store_name = "MASC_ONE_PASSWORD_READ_TIMEOUT_SEC"
let read_timeout_toml_key = Runtime_toml_namespace.path One_password "read_timeout_sec"

let read_timeout_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float read_timeout_toml_key)
    read_timeout_store_name
;;
