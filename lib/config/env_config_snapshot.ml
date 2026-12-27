module Registry = Keeper_runtime_setting_registry
module Transport = Env_config_runtime.Transport

let row ~key ~env ~description ~default ~source value : Yojson.Safe.t =
  let value, error =
    match value with
    | Ok value -> value, []
    | Error message -> None, [ "error", `String message ]
  in
  `Assoc
    ([ "key", Json_encode.string_opt key
     ; "env", Json_encode.string_opt env
     ; "description", `String description
     ; "value", Json_encode.string_opt value
     ; "default", `String default
     ; "source", `String (Registry.source_label source)
     ]
     @ error)
;;

let registry_row (setting : Registry.setting) =
  let value =
    match Registry.effective_value setting with
    | value -> Ok (Some value)
    | exception Env_config_core.Config_error message -> Error message
  in
  row
    ~key:(Registry.toml_key_opt setting)
    ~env:(if Registry.reads_process_env setting then Some setting.env_name else None)
    ~description:setting.description
    ~default:(Registry.default_display setting)
    ~source:(Registry.effective_source setting)
    value
;;

(* A name only the process environment sets: no runtime.toml key feeds it. *)
let variable_row ~default env_name description =
  let value = String_util.option_trim (Sys.getenv_opt env_name) in
  let source =
    match value with
    | None -> Config_boot_overrides.Default
    | Some _ -> Config_boot_overrides.source env_name
  in
  row ~key:None ~env:(Some env_name) ~description ~default ~source (Ok value)
;;

let h2_row () =
  let mode, source = Transport.h2_setting () in
  row
    ~key:None
    ~env:(Some Transport.h2_env_name)
    ~description:Transport.h2_description
    ~default:(Transport.h2_mode_to_string Transport.h2_default)
    ~source
    (Ok (Some (Transport.h2_mode_to_string mode)))
;;

(* The masc_config section a registry row is listed under. Every registry row
   reaches the snapshot through this match, so a row is never restated by hand
   below and a new registry category has to be given a section. *)
type registry_section =
  | Keeper_section
  | Transport_section
  | Web_search_section
  | Session_section
  | Storage_section
  | Dashboard_section
  | Operations_section
  | Runtime_section
  | Process_section

let registry_section : Registry.category -> registry_section = function
  | Turn | Bootstrap | Lifecycle | Heartbeat | Diagnostics | Supervisor | Metrics
  | Memory | Media | Sandbox -> Keeper_section
  | Transport -> Transport_section
  | Web_search -> Web_search_section
  | Session -> Session_section
  | Board | Maintenance -> Storage_section
  | Dashboard -> Dashboard_section
  | Operator -> Operations_section
  | Otel | Lane_addons | Voice | Host_pressure -> Runtime_section
  | Shutdown -> Process_section
;;

let registry_rows section =
  Registry.all
  |> List.filter (fun (setting : Registry.setting) ->
    registry_section setting.category = section)
  |> List.map registry_row
;;

(* The iMessage connector takes a value from its [imessage] table, and from the
   variable only when the table leaves the key out. *)
let imessage_row (knob : Env_setting.String_opt_knob.t) =
  let { Env_config_imessage.chat_db_path
      ; reply_mode
      ; self_chat_guid
      ; poll_interval_sec
      ; cursor_path
      }
    =
    Env_config_imessage.runtime_config ()
  in
  let seconds (interval : Env_config_imessage.Poll_interval.t) =
    Printf.sprintf "%g" (interval :> float)
  in
  let key, description, default, in_file, value =
    match knob with
    | Imessage_chat_db_path ->
      ( "chat_db_path"
      , "Messages.app SQLite store; unset resolves under the account's home"
      , "$HOME/Library/Messages/chat.db"
      , Option.is_some chat_db_path
      , Ok (Some (Env_config_imessage.chat_db_path ())) )
    | Imessage_reply_mode ->
      ( "reply_mode"
      , "iMessage reply mode: self-chat (unset means this) or source-chat"
      , Setting_display.(to_string Unset)
      , Option.is_some reply_mode
      , Ok (Env_config_imessage.reply_mode_opt ()) )
    | Imessage_self_chat_guid ->
      ( "self_chat_guid"
      , "Explicit note-to-self chat handle, shown only as set or not; unset \
         resolves from chat.db"
      , Setting_display.(to_string Derived)
      , Option.is_some self_chat_guid
      , Ok
          (Option.map
             (fun (_ : string) -> Setting_display.(to_string Withheld))
             (Env_config_imessage.self_chat_guid_opt ())) )
    | Imessage_poll_interval_sec ->
      ( "poll_interval_sec"
      , "How often the iMessage connector reads chat.db, in seconds"
      , seconds Env_config_imessage.Poll_interval.default
      , Option.is_some poll_interval_sec
      , Result.map
          (fun interval -> Some (seconds interval))
          (Env_config_imessage.poll_interval_sec ()) )
    | Imessage_cursor_path ->
      ( "cursor_path"
      , "Where the last delivered message ROWID is kept"
      , Setting_display.(to_string Derived)
      , Option.is_some cursor_path
      , Ok (Env_config_imessage.cursor_path_opt ()) )
  in
  let source =
    if in_file
    then Config_boot_overrides.Boot_override
    else if Option.is_some (Env_setting.String_opt_knob.get knob)
    then Config_boot_overrides.Env
    else Config_boot_overrides.Default
  in
  row
    ~key:(Some ("imessage." ^ key))
    ~env:(Some (Env_setting.String_opt_knob.env_name knob))
    ~description
    ~default
    ~source
    value
;;

(* The port [Env_config_core.masc_http_port] reads when MASC_HTTP_PORT is
   unset: the one config/connection.toml in this build names. A build whose
   copy names none shows "(none)", and that reader refuses. *)
let shipped_http_port =
  match Connection_toml.shipped_http_port () with
  | Some port -> string_of_int (port :> int)
  | None -> Setting_display.(to_string Unset)
;;

let endpoint_row () =
  variable_row ~default:Setting_display.(to_string Derived) Env_config_core.mcp_url_env_key
    "MASC MCP endpoint URL (derived from base URL when unset)"
;;

let server_rows () =
  [ variable_row ~default:shipped_http_port Env_config_core.http_port_env_key
      "HTTP server port. masc start --port sets it too, and so does [server] \
       http_port in the workspace's connection.toml"
  ; endpoint_row ()
  ; variable_row ~default:Setting_display.(to_string Unset) "MASC_ASSETS_DIR"
      "Assets directory override; None when unset"
  ; variable_row
      ~default:(Filename.concat "<base path>" Common.owner_lease_dirname)
      "MASC_BASE_PATH_LEASE_DIR"
      "Cross-process BasePath ownership lease directory; every process of a \
       BasePath must be given the same value"
  ]
;;

let log_rows () =
  [ variable_row ~default:"info" Log.level_env_key "Log level override"
  ; variable_row ~default:"debug" Log.routine_level_env_key
      "Routine telemetry log level override (debug|info|warn|error|off)"
  ]
;;

(* Each section is a function: the runtime file is applied after this module
   is linked, so a value is read only when the tool asks. *)
let category_rows =
  [ ("server", server_rows)
  ; ("transport", fun () -> h2_row () :: registry_rows Transport_section)
  ; ("storage", fun () -> registry_rows Storage_section)
  ; ("runtime", fun () -> log_rows () @ registry_rows Runtime_section)
  ; ("inference", fun () -> [ endpoint_row () ])
  ; ("keeper", fun () -> registry_rows Keeper_section)
  ; ("dashboard", fun () -> registry_rows Dashboard_section)
  ; ("operations", fun () -> registry_rows Operations_section)
  ; ("channel", fun () -> List.map imessage_row Env_setting.String_opt_knob.all)
  ; ("process", fun () -> registry_rows Process_section)
  ; ("web_search", fun () -> registry_rows Web_search_section)
  ; ("session", fun () -> registry_rows Session_section)
  ]
;;

let valid_config_category_strings = List.map fst category_rows

let read categories = List.map (fun (name, rows) -> name, `List (rows ())) categories
let all_categories () = read category_rows

let to_json ?server_meta ?generated_at ?cat () =
  let categories =
    match cat with
    | None -> category_rows
    | Some name -> List.filter (fun (key, _) -> String.equal key name) category_rows
  in
  `Assoc
    ((match server_meta with
     | Some meta -> [ ("server", meta) ]
     | None -> [])
    @ (match generated_at with
      | Some value -> [ ("generated_at", `String value) ]
      | None -> [])
    @ [ ("categories", `Assoc (read categories)) ])
;;
