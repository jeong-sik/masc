(** Shared env parsing helpers for memory-related keeper knobs. *)

let accepted_true_bool_tokens = [ "1"; "true"; "yes"; "on"; "enabled" ]
let accepted_false_bool_tokens = [ "0"; "false"; "no"; "off"; "disabled" ]

let parse_bool_token raw =
  let token = String.lowercase_ascii raw in
  if List.exists (String.equal token) accepted_true_bool_tokens
  then Some true
  else if List.exists (String.equal token) accepted_false_bool_tokens
  then Some false
  else None
;;

let invalid_bool name raw =
  raise
    (Env_config_core.Config_error
       (Printf.sprintf "invalid bool for %s: %S" name raw))
;;

let get_bool_logged name ~default =
  match Env_config_core.resolve_value name with
  | Env_config_core.Unset -> default
  | Env_config_core.From_toml (Config_boot_overrides.Bool value) -> value
  | Env_config_core.From_toml (Config_boot_overrides.String raw)
  | Env_config_core.From_env raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then default
      else (
        match parse_bool_token trimmed with
        | Some value -> value
        | None -> invalid_bool name trimmed)
  | Env_config_core.From_toml
      ((Config_boot_overrides.Int _ | Config_boot_overrides.Float _) as v) ->
      invalid_bool name (Config_boot_overrides.typed_value_to_string v)
;;
