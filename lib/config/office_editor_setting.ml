type address =
  | Editor
  | Masc_for_the_editor

let toml_key = function
  | Editor -> "dashboard.office_editor_url"
  | Masc_for_the_editor -> "dashboard.office_editor_masc_url"
;;

let store_name = function
  | Editor -> "MASC_DASHBOARD_OFFICE_EDITOR_URL"
  | Masc_for_the_editor -> "MASC_DASHBOARD_OFFICE_EDITOR_MASC_URL"
;;

let description = function
  | Editor ->
    "Address of an ONLYOFFICE Docs server that opens Excel files for editing; its host name \
     differs from the dashboard's. Unset, Excel files are only viewed, whatever the other \
     office editor settings hold"
  | Masc_for_the_editor -> "Address at which the ONLYOFFICE Docs server reaches masc"
;;

let present name = Option.bind (Env_config_core.raw_value_opt name) String_util.trim_nonempty

let address which =
  match present (store_name which) with
  | None -> Ok None
  | Some text ->
    (match Public_base_url.parse text with
     | Ok url -> Ok (Some url)
     | Error detail -> Error (Printf.sprintf "%s in runtime.toml: %s" (toml_key which) detail))
;;

let secret_file_toml_key = "dashboard.office_editor_secret_file"
let secret_file_store_name = "MASC_DASHBOARD_OFFICE_EDITOR_SECRET_FILE"
let secret_file () = present secret_file_store_name

let socket_folder_toml_key = "dashboard.office_editor_socket_folder"
let socket_folder_store_name = "MASC_DASHBOARD_OFFICE_EDITOR_SOCKET_FOLDER"
let socket_folder () = present socket_folder_store_name
