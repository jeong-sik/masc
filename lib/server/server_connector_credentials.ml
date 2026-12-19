let discord_credentials_file ~base_path =
  Filename.concat
    (Common.connector_state_dir_of_base ~base_path Common.Connector_discord)
    "credentials.toml"
;;

let telegram_credentials_file ~base_path =
  Filename.concat
    (Common.connector_state_dir_of_base ~base_path Common.Connector_telegram)
    "credentials.toml"
;;

let slack_shared_credentials_file ~base_path =
  Filename.concat
    (Common.connector_state_dir_of_base ~base_path Common.Connector_slack)
    "shared_credentials.toml"
;;

type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

let write_error_to_string = function
  | Write_before_rename detail | Write_after_rename detail -> detail
;;

type slack_shared_tokens = {
  app_token : string;
  bot_token : string;
}

(* Otoml's parse error messages quote the offending input line, which may be a
   raw bot token. Keep only line/column positions so secrets never leak. *)
let parse_secret_toml content =
  match Otoml.Parser.from_string content with
  | toml -> Ok toml
  | exception Otoml.Parse_error (Some (line, column), _) ->
    Error (Printf.sprintf "credentials file is not valid TOML at line %d, character %d" line column)
  | exception Otoml.Parse_error (None, _) ->
    Error "credentials file is not valid TOML"
  | exception Otoml.Duplicate_key _ ->
    Error "credentials file has a repeated key or table"
  | exception Failure _ ->
    Error "credentials file is not valid TOML"
;;

let read_required_secret_string toml ~key =
  match Otoml.find_opt toml Fun.id [ key ] with
  | None -> Error (Printf.sprintf "credentials file is missing %s" key)
  | Some (Otoml.TomlString raw) ->
    (match String.trim raw with
     | "" -> Error (Printf.sprintf "credentials file has empty %s" key)
     | trimmed -> Ok trimmed)
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
      | Otoml.TomlArray _ | Otoml.TomlTableArray _
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Printf.sprintf "credentials file field %s must be a string" key)
;;

let read_optional_secret_toml ~path ~decode =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (err, _, _) ->
    Error (Printf.sprintf "cannot inspect credentials file (%s)" (Unix.error_message err))
  | st when st.Unix.st_kind <> Unix.S_REG ->
    Error "credentials path is not a regular file"
  | (_ : Unix.stats) ->
    let open Result.Syntax in
    let* content =
      Safe_ops.read_file_safe path
      |> Result.map_error (fun _detail -> "cannot read credentials file")
    in
    let* toml = parse_secret_toml content in
    let* decoded = decode toml in
    Ok (Some decoded)
;;

let ensure_connector_dir ~base_path connector =
  let dir = Common.connector_state_dir_of_base ~base_path connector in
  let parent = Filename.dirname dir in
  try
    Fs_compat.mkdir_p parent;
    Eio_guard.run_in_systhread ~label:"connector-credentials-mkdir" (fun () ->
      (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let st = Unix.lstat dir in
      if st.Unix.st_kind <> Unix.S_DIR
      then Error ("connector directory path is not a directory: " ^ dir)
      else (
        Unix.chmod dir 0o700;
        Ok dir))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, fn, _) ->
    Error
      (Printf.sprintf
         "cannot prepare connector credentials directory (%s): %s"
         fn
         (Unix.error_message err))
  | Sys_error detail ->
    Error ("cannot prepare connector credentials directory: " ^ detail)
;;

let write_secret_toml ~base_path ~connector ~path ~content ~on_published =
  match ensure_connector_dir ~base_path connector with
  | Error detail -> Error (Write_before_rename detail)
  | Ok _dir ->
    (match
       Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
         Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
         output_string oc content;
         flush oc)
     with
     | Ok () ->
       on_published ();
       Ok ()
     | Error failure ->
       (match failure.exception_ with
        | Eio.Cancel.Cancelled _ ->
          Printexc.raise_with_backtrace failure.exception_ failure.backtrace
        | _ ->
          let detail = Fs_compat.atomic_replace_failure_to_string failure in
          (match failure.stage with
           | Fs_compat.Before_rename -> Error (Write_before_rename detail)
           | Fs_compat.After_rename ->
             on_published ();
             Error (Write_after_rename detail))))
;;

let fsync_dir_best_effort dir =
  try
    let fd = Unix.openfile dir [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () -> try Unix.fsync fd with Unix.Unix_error _ -> ())
  with
  | Unix.Unix_error _ -> ()
;;

let delete_secret_file ~path ~on_deleted =
  try
    let removed =
      Eio_guard.run_in_systhread ~label:"connector-credentials-delete" (fun () ->
        match Unix.unlink path with
        | () ->
          fsync_dir_best_effort (Filename.dirname path);
          Ok true
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false)
    in
    (match removed with
     | Ok _ -> on_deleted ()
     | Error _ -> ());
    removed
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, fn, _) ->
    Error
      (Printf.sprintf
         "cannot delete connector credentials file (%s): %s"
         fn
         (Unix.error_message err))
  | Sys_error detail -> Error ("cannot delete connector credentials file: " ^ detail)
;;

let format_bot_token_toml ~bot_token =
  Otoml.Printer.to_string
    (Otoml.TomlTable [ "bot_token", Otoml.TomlString bot_token ])
;;

let format_slack_shared_toml ~app_token ~bot_token =
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ "app_token", Otoml.TomlString app_token
       ; "bot_token", Otoml.TomlString bot_token
       ])
;;

let read_discord_bot_token ~base_path =
  read_optional_secret_toml
    ~path:(discord_credentials_file ~base_path)
    ~decode:(fun toml -> read_required_secret_string toml ~key:"bot_token")
;;

let write_discord_bot_token ~base_path ~bot_token =
  let trimmed = String.trim bot_token in
  if String.equal trimmed ""
  then Error (Write_before_rename "bot_token must not be empty")
  else
    write_secret_toml
      ~base_path
      ~connector:Common.Connector_discord
      ~path:(discord_credentials_file ~base_path)
      ~content:(format_bot_token_toml ~bot_token:trimmed)
      ~on_published:(fun () -> Env_config_discord.configure_file_token (Some trimmed))
;;

let delete_discord_bot_token ~base_path =
  delete_secret_file
    ~path:(discord_credentials_file ~base_path)
    ~on_deleted:(fun () -> Env_config_discord.configure_file_token None)
;;

let read_telegram_bot_token ~base_path =
  read_optional_secret_toml
    ~path:(telegram_credentials_file ~base_path)
    ~decode:(fun toml -> read_required_secret_string toml ~key:"bot_token")
;;

let write_telegram_bot_token ~base_path ~bot_token =
  let trimmed = String.trim bot_token in
  if String.equal trimmed ""
  then Error (Write_before_rename "bot_token must not be empty")
  else
    write_secret_toml
      ~base_path
      ~connector:Common.Connector_telegram
      ~path:(telegram_credentials_file ~base_path)
      ~content:(format_bot_token_toml ~bot_token:trimmed)
      ~on_published:(fun () -> Env_config_telegram.configure_file_token (Some trimmed))
;;

let delete_telegram_bot_token ~base_path =
  delete_secret_file
    ~path:(telegram_credentials_file ~base_path)
    ~on_deleted:(fun () -> Env_config_telegram.configure_file_token None)
;;

let read_slack_shared_tokens ~base_path =
  read_optional_secret_toml
    ~path:(slack_shared_credentials_file ~base_path)
    ~decode:(fun toml ->
      let open Result.Syntax in
      let* app_token = read_required_secret_string toml ~key:"app_token" in
      let* bot_token = read_required_secret_string toml ~key:"bot_token" in
      Ok { app_token; bot_token })
;;

let write_slack_shared_tokens ~base_path ~app_token ~bot_token =
  let app_token = String.trim app_token in
  let bot_token = String.trim bot_token in
  if String.equal app_token "" || String.equal bot_token ""
  then Error (Write_before_rename "app_token and bot_token must not be empty")
  else
    write_secret_toml
      ~base_path
      ~connector:Common.Connector_slack
      ~path:(slack_shared_credentials_file ~base_path)
      ~content:(format_slack_shared_toml ~app_token ~bot_token)
      ~on_published:(fun () ->
        Env_config_slack.configure_shared_file_tokens (Some (app_token, bot_token)))
;;

let delete_slack_shared_tokens ~base_path =
  delete_secret_file
    ~path:(slack_shared_credentials_file ~base_path)
    ~on_deleted:(fun () -> Env_config_slack.configure_shared_file_tokens None)
;;

(* ---- Runtime TOML connector policy & iMessage config loaders ---- *)

type connector_config_error =
  | Unreadable of string
  | Invalid_toml of string
  | Invalid_field of {
      path : string;
      field : string;
      detail : string;
    }

let connector_config_error_to_string = function
  | Unreadable path -> "connector configuration cannot be read: " ^ path
  | Invalid_toml path -> "connector configuration is invalid TOML: " ^ path
  | Invalid_field { path; field; detail } ->
    Printf.sprintf "%s (%s) in %s" field detail path
;;

let read_optional_runtime_toml_doc ~path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error _ -> Error (Unreadable path)
  | (_ : Unix.stats) ->
    (match Safe_ops.read_file_safe path with
     | Error _ -> Error (Unreadable path)
     | Ok contents ->
       (match Otoml.Parser.from_string_result contents with
        | Error _ -> Error (Invalid_toml path)
        | Ok toml -> Ok (Some toml)))
;;

(* A connector's [enabled] that the workspace file leaves out, or a workspace
   without the file, reads the value this build's config/runtime.toml holds.
   The default lives in that file alone. *)
let resolve_enabled_flag ~path ~namespace doc_opt =
  let enabled_path = [ Runtime_toml_namespace.key namespace; "enabled" ] in
  let shipped () = Ok (Shipped_runtime_toml.bool (String.concat "." enabled_path)) in
  match doc_opt with
  | None -> shipped ()
  | Some toml ->
    (match Field_resolution.resolve_bool toml enabled_path with
     | Field_resolution.Missing -> shipped ()
     | Field_resolution.Present enabled -> Ok enabled
     | Field_resolution.Type_mismatch _ ->
       Error
         (Invalid_field
            { path; field = String.concat "." enabled_path; detail = "must be a boolean" }))
;;

let load_discord_enabled ~path =
  let open Result.Syntax in
  let* doc_opt = read_optional_runtime_toml_doc ~path in
  let* enabled = resolve_enabled_flag ~path ~namespace:Runtime_toml_namespace.Discord doc_opt in
  Ok (if enabled then Env_config_discord.Enabled else Env_config_discord.Disabled)
;;

let load_telegram_enabled ~path =
  let open Result.Syntax in
  let* doc_opt = read_optional_runtime_toml_doc ~path in
  let* enabled = resolve_enabled_flag ~path ~namespace:Runtime_toml_namespace.Telegram doc_opt in
  Ok (if enabled then Env_config_telegram.Enabled else Env_config_telegram.Disabled)
;;

let contains_control_chars s =
  String.exists (fun c -> Char.equal c '\n' || Char.equal c '\r' || Char.equal c '\000') s
;;

let resolve_optional_trimmed_string toml ~table ~field =
  match Field_resolution.resolve_string toml [ table; field ] with
  | Field_resolution.Missing -> Ok None
  | Field_resolution.Present raw ->
    if contains_control_chars raw
    then Error (Printf.sprintf "%s.%s must not contain control characters" table field)
    else (
      let trimmed = String.trim raw in
      if String.equal trimmed "" then Ok None else Ok (Some trimmed))
  | Field_resolution.Type_mismatch _ ->
    Error (Printf.sprintf "%s.%s must be a string" table field)
;;

let min_imessage_poll_interval_sec = 0.5
let max_imessage_poll_interval_sec = 300.0

let resolve_optional_imessage_poll_interval toml ~table =
  match Otoml.find_opt toml Fun.id [ table; "poll_interval_sec" ] with
  | None -> Ok None
  | Some (Otoml.TomlFloat seconds) when Float.is_finite seconds ->
    if seconds < min_imessage_poll_interval_sec || seconds > max_imessage_poll_interval_sec
    then
      Error
        (Printf.sprintf
           "%s.poll_interval_sec must be between %g and %g seconds, got %g"
           table
           min_imessage_poll_interval_sec
           max_imessage_poll_interval_sec
           seconds)
    else Ok (Some (Printf.sprintf "%g" seconds))
  | Some (Otoml.TomlInteger n) ->
    let seconds = float_of_int n in
    if seconds < min_imessage_poll_interval_sec || seconds > max_imessage_poll_interval_sec
    then
      Error
        (Printf.sprintf
           "%s.poll_interval_sec must be between %g and %g seconds, got %g"
           table
           min_imessage_poll_interval_sec
           max_imessage_poll_interval_sec
           seconds)
    else Ok (Some (Printf.sprintf "%g" seconds))
  | Some
      ( Otoml.TomlFloat _ | Otoml.TomlString _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
      | Otoml.TomlArray _ | Otoml.TomlTableArray _
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Printf.sprintf "%s.poll_interval_sec must be a finite number" table)
;;

let parse_imessage_runtime_config toml =
  let open Result.Syntax in
  let table = Runtime_toml_namespace.(key Imessage) in
  let* reply_mode_raw = resolve_optional_trimmed_string toml ~table ~field:"reply_mode" in
  let* reply_mode =
    match reply_mode_raw with
    | None -> Ok None
    | Some raw ->
      (match Channel_gate_imessage_state.parse_reply_mode raw with
       | Ok mode -> Ok (Some (Channel_gate_imessage_state.reply_mode_to_string mode))
       | Error detail -> Error (Printf.sprintf "%s.reply_mode: %s" table detail))
  in
  let* poll_interval_sec = resolve_optional_imessage_poll_interval toml ~table in
  let* chat_db_path = resolve_optional_trimmed_string toml ~table ~field:"chat_db_path" in
  let* self_chat_guid = resolve_optional_trimmed_string toml ~table ~field:"self_chat_guid" in
  let* cursor_path = resolve_optional_trimmed_string toml ~table ~field:"cursor_path" in
  Ok
    { Env_config_imessage.reply_mode
    ; poll_interval_sec
    ; chat_db_path
    ; self_chat_guid
    ; cursor_path
    }
;;

let load_imessage_config ~path =
  let open Result.Syntax in
  let* doc_opt = read_optional_runtime_toml_doc ~path in
  let* enabled = resolve_enabled_flag ~path ~namespace:Runtime_toml_namespace.Imessage doc_opt in
  let* runtime_cfg =
    match doc_opt with
    | None -> Ok Env_config_imessage.empty_runtime_config
    | Some toml ->
      parse_imessage_runtime_config toml
      |> Result.map_error (fun detail ->
        Invalid_field { path; field = "imessage"; detail })
  in
  let state =
    if enabled then Env_config_imessage.Enabled else Env_config_imessage.Disabled
  in
  Ok (state, runtime_cfg)
;;

let configure_all ~base_path ~config_root =
  (* 1. Load 0600 credential files into config boundaries before gateways start. *)
  (match read_discord_bot_token ~base_path with
   | Ok token_opt -> Env_config_discord.configure_file_token token_opt
   | Error detail ->
     Env_config_discord.configure_file_token None;
     Log.Server.error "Discord credentials file ignored (%s)" detail);
  (match read_telegram_bot_token ~base_path with
   | Ok token_opt -> Env_config_telegram.configure_file_token token_opt
   | Error detail ->
     Env_config_telegram.configure_file_token None;
     Log.Server.error "Telegram credentials file ignored (%s)" detail);
  (match read_slack_shared_tokens ~base_path with
   | Ok (Some { app_token; bot_token }) ->
     Env_config_slack.configure_shared_file_tokens (Some (app_token, bot_token))
   | Ok None -> Env_config_slack.configure_shared_file_tokens None
   | Error detail ->
     Env_config_slack.configure_shared_file_tokens None;
     Log.Server.error "Slack shared credentials file ignored (%s)" detail);
  (* 2. Load [discord], [telegram], and [imessage] policies from runtime.toml. *)
  let runtime_path = Filename.concat config_root Config_dir_resolver.runtime_toml_filename in
  let discord_state =
    match load_discord_enabled ~path:runtime_path with
    | Ok state -> state
    | Error err ->
      let detail = connector_config_error_to_string err in
      Log.Server.error "%s; Discord connector will not start" detail;
      Env_config_discord.Invalid_configuration detail
  in
  Env_config_discord.configure_connector discord_state;
  let telegram_state =
    match load_telegram_enabled ~path:runtime_path with
    | Ok state -> state
    | Error err ->
      let detail = connector_config_error_to_string err in
      Log.Server.error "%s; Telegram connector will not start" detail;
      Env_config_telegram.Invalid_configuration detail
  in
  Env_config_telegram.configure_connector telegram_state;
  match load_imessage_config ~path:runtime_path with
  | Ok (imessage_state, runtime_cfg) ->
    Env_config_imessage.configure_runtime_config runtime_cfg;
    Env_config_imessage.configure_connector imessage_state
  | Error err ->
    let detail = connector_config_error_to_string err in
    Log.Server.error "%s; iMessage connector will not start" detail;
    Env_config_imessage.configure_runtime_config Env_config_imessage.empty_runtime_config;
    Env_config_imessage.configure_connector
      (Env_config_imessage.Invalid_configuration detail)
;;
