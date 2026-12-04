(* The three values live in the runtime.toml this masc build carries, under
   [transport], with the reasons for them. A value the workspace's runtime.toml
   holds comes first. *)
let max_concurrent_streams_toml_key = "transport.h2_max_concurrent_streams"
let max_pending_bytes_toml_key = "transport.h2_max_pending_response_bytes"
let initial_window_size_toml_key = "transport.h2_initial_window_size"

(* The largest value SETTINGS_MAX_CONCURRENT_STREAMS and
   SETTINGS_INITIAL_WINDOW_SIZE carry (RFC 9113 §6.5.2). *)
let max_settings_value = 0x7fffffff

let within ~name ~toml_key ~min_value ~max_value =
  let check_value value =
    if value >= min_value && value <= max_value then value
    else raise (Env_config_core.Config_error
      (Printf.sprintf "%s must be an integer in [%d,%d]" name min_value max_value))
  in
  match Env_config_core.resolve_value name with
  | Env_config_core.Unset -> check_value (Shipped_runtime_toml.int toml_key)
  | Env_config_core.From_toml (Config_boot_overrides.Int value) -> check_value value
  | Env_config_core.From_toml (Config_boot_overrides.String raw)
  | Env_config_core.From_env raw ->
    (match int_of_string_opt (String.trim raw) with
     | Some value -> check_value value
     | None -> raise (Env_config_core.Config_error
       (Printf.sprintf "%s must be an integer in [%d,%d]" name min_value max_value)))
  | Env_config_core.From_toml (Config_boot_overrides.Bool _ | Config_boot_overrides.Float _) ->
    raise (Env_config_core.Config_error
      (Printf.sprintf "%s must be an integer in [%d,%d]" name min_value max_value))

let max_concurrent_streams () =
  within ~name:"MASC_H2_MAX_CONCURRENT_STREAMS"
    ~toml_key:max_concurrent_streams_toml_key ~min_value:1 ~max_value:max_settings_value
let max_pending_bytes () =
  within ~name:"MASC_H2_MAX_PENDING_RESPONSE_BYTES"
    ~toml_key:max_pending_bytes_toml_key ~min_value:1 ~max_value:max_int
let initial_window_size () =
  within ~name:"MASC_H2_INITIAL_WINDOW_SIZE"
    ~toml_key:initial_window_size_toml_key ~min_value:1 ~max_value:max_settings_value
