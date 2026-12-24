(** Env_config_imessage — iMessage connector config and env accessors.

    Centralizes the iMessage runtime.toml overrides and env reads at the config
    boundary so neither the connector state module nor the in-process gateway
    holds a direct [Sys.getenv_opt] call. *)

(* All five env vars keep the [MASC_IMESSAGE_] namespace. iMessage has no
   credential — it is authorized by macOS grants on the process, not by a token
   — so everything below is MASC policy. Live [runtime.toml] [[imessage]] values
   are stored in [runtime_config_ref] and take precedence over env defaults so
   dashboard edits hot-reload without restarting the server. *)

type connector_state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

module Poll_interval = struct
  type t = float

  let default = 2.
  let min = 0.5

  (* Bounded above as well: a cadence measured in hours is a configuration
     mistake that would look like a dead connector. *)
  let max = 300.

  let of_seconds seconds =
    if Float.is_finite seconds && seconds >= min && seconds <= max
    then Ok seconds
    else
      Error (Printf.sprintf "must be between %g and %g seconds, got %g" min max seconds)
  ;;
end

type runtime_config = {
  reply_mode : string option;
  poll_interval_sec : Poll_interval.t option;
  chat_db_path : string option;
  self_chat_guid : string option;
  cursor_path : string option;
}

let empty_runtime_config =
  { reply_mode = None
  ; poll_interval_sec = None
  ; chat_db_path = None
  ; self_chat_guid = None
  ; cursor_path = None
  }
;;

let state = Atomic.make Enabled
let runtime_config_ref : runtime_config Atomic.t = Atomic.make empty_runtime_config

let connector_state () = Atomic.get state

let is_enabled () =
  match connector_state () with
  | Enabled -> true
  | Disabled | Invalid_configuration _ -> false
;;

let configure_connector value = Atomic.set state value

let unavailable_reason_of_state = function
  | Enabled -> None
  | Disabled -> Some "iMessage connector disabled by [imessage] enabled=false"
  | Invalid_configuration detail -> Some detail
;;

let unavailable_reason () = unavailable_reason_of_state (connector_state ())

let configure_runtime_config (cfg : runtime_config) =
  Atomic.set
    runtime_config_ref
    { reply_mode = Env_config_core.trim_opt cfg.reply_mode
    ; poll_interval_sec = cfg.poll_interval_sec
    ; chat_db_path = Env_config_core.trim_opt cfg.chat_db_path
    ; self_chat_guid = Env_config_core.trim_opt cfg.self_chat_guid
    ; cursor_path = Env_config_core.trim_opt cfg.cursor_path
    }
;;

let runtime_config () = Atomic.get runtime_config_ref

let resolve_opt ~override (knob : Env_setting.String_opt_knob.t) =
  match override with
  | Some _ as value -> value
  | None ->
    (match Env_setting.String_opt_knob.get knob with
     | Some _ as env_value -> env_value
     | None ->
       Config_boot_overrides.get_opt (Env_setting.String_opt_knob.env_name knob)
       |> Env_config_core.trim_opt)
;;

(* Apple's fixed location, relative to the account's home. *)
let chat_db_relative_path = "Library/Messages/chat.db"

let chat_db_path_opt () =
  let cfg = Atomic.get runtime_config_ref in
  resolve_opt ~override:cfg.chat_db_path Env_setting.String_opt_knob.Imessage_chat_db_path
;;

let chat_db_path () =
  match chat_db_path_opt () with
  | Some path -> path
  | None ->
    let home = Option.value (Sys.getenv_opt "HOME") ~default:"" in
    Filename.concat home chat_db_relative_path
;;

let reply_mode_opt () =
  let cfg = Atomic.get runtime_config_ref in
  resolve_opt ~override:cfg.reply_mode Env_setting.String_opt_knob.Imessage_reply_mode
;;

let self_chat_guid_opt () =
  let cfg = Atomic.get runtime_config_ref in
  resolve_opt ~override:cfg.self_chat_guid Env_setting.String_opt_knob.Imessage_self_chat_guid
;;

let poll_interval_sec () =
  let knob = Env_setting.String_opt_knob.Imessage_poll_interval_sec in
  let refused detail = Env_setting.String_opt_knob.env_name knob ^ " " ^ detail in
  match (Atomic.get runtime_config_ref).poll_interval_sec with
  | Some seconds -> Ok seconds
  | None ->
    (match resolve_opt ~override:None knob with
     | None -> Ok Poll_interval.default
     | Some raw ->
       (match float_of_string_opt (String.trim raw) with
        | None -> Error (refused (Printf.sprintf "is not a number: %S" raw))
        | Some seconds ->
          Result.map_error refused (Poll_interval.of_seconds seconds)))
;;

let cursor_path_opt () =
  let cfg = Atomic.get runtime_config_ref in
  resolve_opt ~override:cfg.cursor_path Env_setting.String_opt_knob.Imessage_cursor_path
;;
