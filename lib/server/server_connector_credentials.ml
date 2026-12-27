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

(* A file that is in place is the one the next start reads, so the process
   takes it too, even when the sync of its folder failed. *)
let write_secret_toml ~path ~content ~on_published =
  let written = Server_connector_secret_file.write ~path content in
  (match written with
   | Ok () | Error (Server_connector_secret_file.Write_after_rename _) -> on_published ()
   | Error (Server_connector_secret_file.Write_before_rename _) -> ());
  written
;;

let delete_secret_file ~path ~on_deleted =
  try
    let removed =
      Eio_guard.run_in_systhread ~label:"connector-credentials-delete" (fun () ->
        match Unix.unlink path with
        | () ->
          Server_connector_secret_file.sync_folder (Filename.dirname path);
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

let read_discord_bot_token ~base_path =
  read_optional_secret_toml
    ~path:(discord_credentials_file ~base_path)
    ~decode:(fun toml -> read_required_secret_string toml ~key:"bot_token")
;;

let save_discord_bot_token ~on_published ~base_path ~bot_token =
  let trimmed = String.trim bot_token in
  if String.equal trimmed ""
  then
    Error (Server_connector_secret_file.Write_before_rename "bot_token must not be empty")
  else
    write_secret_toml
      ~path:(discord_credentials_file ~base_path)
      ~content:(format_bot_token_toml ~bot_token:trimmed)
      ~on_published:(fun () -> on_published trimmed)
;;

let write_discord_bot_token ~base_path ~bot_token =
  save_discord_bot_token
    ~on_published:(fun token -> Env_config_discord.configure_file_token (Some token))
    ~base_path
    ~bot_token
;;

let write_discord_bot_token_for_next_start ~base_path ~bot_token =
  save_discord_bot_token ~on_published:(fun (_ : string) -> ()) ~base_path ~bot_token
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

let save_telegram_bot_token ~on_published ~base_path ~bot_token =
  let trimmed = String.trim bot_token in
  if String.equal trimmed ""
  then
    Error (Server_connector_secret_file.Write_before_rename "bot_token must not be empty")
  else
    write_secret_toml
      ~path:(telegram_credentials_file ~base_path)
      ~content:(format_bot_token_toml ~bot_token:trimmed)
      ~on_published:(fun () -> on_published trimmed)
;;

let write_telegram_bot_token ~base_path ~bot_token =
  save_telegram_bot_token
    ~on_published:(fun token -> Env_config_telegram.configure_file_token (Some token))
    ~base_path
    ~bot_token
;;

let write_telegram_bot_token_for_next_start ~base_path ~bot_token =
  save_telegram_bot_token ~on_published:(fun (_ : string) -> ()) ~base_path ~bot_token
;;

let delete_telegram_bot_token ~base_path =
  delete_secret_file
    ~path:(telegram_credentials_file ~base_path)
    ~on_deleted:(fun () -> Env_config_telegram.configure_file_token None)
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

let load_enabled ~namespace ~path =
  let open Result.Syntax in
  let* doc_opt = read_optional_runtime_toml_doc ~path in
  let* enabled = resolve_enabled_flag ~path ~namespace doc_opt in
  Ok (Connector_config.state_of_enabled enabled)
;;

let load_discord_enabled = load_enabled ~namespace:Runtime_toml_namespace.Discord
let load_telegram_enabled = load_enabled ~namespace:Runtime_toml_namespace.Telegram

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

let resolve_optional_imessage_poll_interval toml ~table =
  let within seconds =
    match Env_config_imessage.Poll_interval.of_seconds seconds with
    | Ok seconds -> Ok (Some seconds)
    | Error detail -> Error (Printf.sprintf "%s.poll_interval_sec %s" table detail)
  in
  match Otoml.find_opt toml Fun.id [ table; "poll_interval_sec" ] with
  | None -> Ok None
  | Some (Otoml.TomlFloat seconds) when Float.is_finite seconds -> within seconds
  | Some (Otoml.TomlInteger n) -> within (float_of_int n)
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
  Ok (Connector_config.state_of_enabled enabled, runtime_cfg)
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
  (* 2. Load [discord], [telegram], and [imessage] policies from runtime.toml. *)
  let runtime_path = Filename.concat config_root Config_dir_resolver.runtime_toml_filename in
  let invalid connector err =
    let detail = connector_config_error_to_string err in
    Log.Server.error "%s; %s connector will not start" detail connector;
    Connector_config.Invalid_configuration detail
  in
  let state connector = function
    | Ok state -> state
    | Error err -> invalid connector err
  in
  Env_config_discord.configure_connector
    (state "Discord" (load_discord_enabled ~path:runtime_path));
  Env_config_telegram.configure_connector
    (state "Telegram" (load_telegram_enabled ~path:runtime_path));
  match load_imessage_config ~path:runtime_path with
  | Ok (imessage_state, runtime_cfg) ->
    Env_config_imessage.configure_runtime_config runtime_cfg;
    Env_config_imessage.configure_connector imessage_state
  | Error err ->
    let state = invalid "iMessage" err in
    Env_config_imessage.configure_runtime_config Env_config_imessage.empty_runtime_config;
    Env_config_imessage.configure_connector state
;;
