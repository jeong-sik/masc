(* Verification must not inherit MCP servers, plugins, hooks, or instructions.
   Only connection/auth configuration is projected into this private home. *)
let connection_key = function
  | "model" | "model_provider" | "model_reasoning_effort"
  | "model_providers" | "chatgpt_base_url" | "forced_login_method"
  | "forced_chatgpt_workspace_id" -> true
  | _ -> false
;;

let credentials_store_key = "cli_auth_credentials_store"
let credentials_store_file = "file"

type purpose =
  | Verification
  | Asks_first

(* Feature keys the private home turns off. A verification client runs no
   hook. An asks-first client does not turn hooks off, because Codex asks
   its pre-tool hook before the tool calls it asks about, and also loses the
   two built-in tools a feature key can remove that the read posture leaves:
   image viewing and sleep (codex-cli 0.177.4: with both keys false neither
   tool is in the request).
   [apps] is not listed: Runtime_codex_app_server.client_argv turns it off
   for every Codex client, and [cli_overrides] repeats each key listed here
   as another -c. *)
let disabled_features purpose =
  let hooks, asks_first_only =
    match purpose with
    | Verification -> [ "hooks" ], []
    | Asks_first -> [], [ "view_image"; "sleep_tool" ]
  in
  [ "plugins" ]
  @ hooks
  @ [ "enable_mcp_apps"; "skill_search"; "skill_mcp_dependency_install"
    ; "multi_agent"; "multi_agent_v2"; "browser_use"; "browser_use_external"
    ; "browser_use_full_cdp_access"; "computer_use"; "in_app_browser"
    ; "shell_tool"; "unified_exec" ]
  @ asks_first_only
;;

let project_config ?(disabled_mcp_servers = []) ?(purpose = Verification) body =
  try match Otoml.Parser.from_string_result body with
  | Error _ -> Error "The Codex connection configuration could not be parsed."
  | Ok doc ->
    let fields = Otoml.get_table doc in
    if List.mem_assoc "profile" fields || List.mem_assoc "profiles" fields then
      Error "Codex no longer selects inline profile/profiles settings. Move the intended connection into this account home's config.toml; MASC does not pass --profile."
    else
    let projected = List.filter (fun (key, _) -> connection_key key) fields in
    Ok (Otoml.Printer.to_string (Otoml.TomlTable (projected @ [
      "mcp_servers", Otoml.TomlTable (List.map (fun name -> name,
        Otoml.TomlTable ["enabled", Otoml.TomlBoolean false]) disabled_mcp_servers);
      credentials_store_key, Otoml.TomlString credentials_store_file;
      "web_search", Otoml.TomlString "disabled";
      "features", Otoml.TomlTable (List.map (fun key -> key, Otoml.TomlBoolean false)
        (disabled_features purpose))
    ])))
  with Otoml.Type_error _ -> Error "The Codex connection configuration has invalid field types."
;;

let server_names body =
  let doc = Otoml.Parser.from_string body in
  match Otoml.find_opt doc Otoml.get_table [ "mcp_servers" ] with
  | None -> []
  | Some servers -> List.map fst servers
;;

let disabled_server_names ~home =
  server_names (Fs_compat.load_file (Filename.concat home "config.toml"))
;;

(* Codex CLI splits override paths on dots without TOML quoting. Exact server
   names go inside a TOML inline table, not in the dotted override path. On
   codex-cli 0.179.0 this table merges into the home's [mcp_servers]: a server
   it does not name stays on, and an empty table turns nothing off. *)
let mcp_servers_off names =
  "mcp_servers={"
  ^ String.concat
      ","
      (List.map
         (fun name -> Printf.sprintf "\"%s\"={enabled=false}" (Toml_line_editor.escape_string name))
         names)
  ^ "}"
;;

let configured_server_names ~home =
  let path = Filename.concat home "config.toml" in
  match Fs_compat.load_file_opt path with
  | exception Sys_error detail -> Error detail
  | None -> Ok []
  | Some body ->
    (match Otoml.Parser.from_string_result body with
     | Error detail -> Error (Printf.sprintf "%s could not be parsed: %s" path detail)
     | Ok doc ->
       (match Otoml.find_opt doc Otoml.get_table [ "mcp_servers" ] with
        | None -> Ok []
        | Some servers -> Ok (List.map fst servers)
        | exception Otoml.Type_error detail ->
          Error (Printf.sprintf "%s: mcp_servers is not a table: %s" path detail)))
;;

let cli_overrides ~home =
  let doc = Otoml.Parser.from_string
    (Fs_compat.load_file (Filename.concat home "config.toml")) in
  let features = match Otoml.find_opt doc Otoml.get_table ["features"] with
    | None -> []
    | Some fields -> List.map (fun (name, _) ->
      Printf.sprintf "features.%s=false" name) fields in
  [ "web_search=\"disabled\""
  ; Printf.sprintf "%s=\"%s\"" credentials_store_key credentials_store_file ]
  @ features
  @ [ mcp_servers_off (disabled_server_names ~home) ]
;;

let prepared_as purpose ~home =
  try
    let doc =
      Otoml.Parser.from_string (Fs_compat.load_file (Filename.concat home "config.toml"))
    in
    match Otoml.find_opt doc Otoml.get_table [ "features" ] with
    | None -> false
    | Some fields ->
      List.for_all (fun (_, value) -> value = Otoml.TomlBoolean false) fields
      && List.equal
           String.equal
           (List.sort String.compare (List.map fst fields))
           (List.sort String.compare (disabled_features purpose))
  with
  | Sys_error _ | Otoml.Parse_error _ | Otoml.Type_error _ -> false
;;

let inherited_server_names ~directory =
  let rec ancestors path =
    let config = Filename.concat path ".codex/config.toml" in
    let parent = Filename.dirname path in
    config :: (if parent = path then [] else ancestors parent)
  in
  (* Codex's documented Unix system configuration layer is independent of
     CODEX_HOME. CLI overrides below outrank it and project ancestor layers. *)
  (* The original user home is absent from the isolated client's layers.
     Do not add disabled-only entries for those absent servers: Codex still
     requires a transport definition even when a server is disabled. *)
  let paths = "/etc/codex/config.toml" :: ancestors directory in
  paths |> List.concat_map (fun path ->
    if Sys.file_exists path then server_names (Fs_compat.load_file path) else [])
  |> List.sort_uniq String.compare
;;

(* A private home holds no login of its own. Codex writes a refreshed login
   into the home it runs in: from a copy, the new tokens would stay in the
   copy and go with it, and the source home would keep a refresh token that
   has been used. Through a link Codex writes the source home's file
   (codex-cli 0.179.0 follows the link to write and leaves the link in
   place; RFC-a-walk-runs-on-a-runtime-that-asks-first §3.8). [Writer_lock]
   is the lock Codex takes in its own home before it reads a login to change
   it: linked, every home of one login takes the same one. *)
type shared_login_file =
  | Login
  | Writer_lock

let shared_login_files = [ Login; Writer_lock ]

let shared_login_file_name = function
  | Login -> "auth.json"
  | Writer_lock -> "auth.lock"
;;

(* The lock Codex takes beside the file a login resolves to, before it
   writes that file. Codex finds it through the [Login] link, so a private
   home holds no link for it. *)
let commit_lock_file = shared_login_file_name Login ^ ".lock"
let source_lock_files = [ shared_login_file_name Writer_lock; commit_lock_file ]
let auth_path ~codex_home = Filename.concat codex_home (shared_login_file_name Login)

let prepare ?(purpose = Verification) ~source_home ~directory () =
  let ( let* ) = Result.bind in
  let* source = Runtime_account_home.of_string source_home in
  try
  let source_config = Filename.concat source "config.toml" in
  let body = if Sys.file_exists source_config then Fs_compat.load_file source_config else "" in
  match project_config ~disabled_mcp_servers:(inherited_server_names ~directory) ~purpose body with
  | Error _ as error -> error
  | Ok config ->
    let destination = Filename.concat directory "codex-home" in
    Unix.mkdir destination 0o700;
    let write name content =
      let channel = open_out_gen [ Open_wronly; Open_creat; Open_excl; Open_binary ] 0o600
        (Filename.concat destination name) in
      Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel content)
    in
    write "config.toml" config;
    (* [source] is absolute ([Runtime_account_home.of_string]), so each link
       names its file whatever the directory Codex is started in. The lock
       may not exist yet: Codex creates it through the link. *)
    if Sys.file_exists (auth_path ~codex_home:source)
    then
      List.iter
        (fun file ->
           let name = shared_login_file_name file in
           Unix.symlink (Filename.concat source name) (Filename.concat destination name))
        shared_login_files;
    Ok destination
  with
  | Otoml.Type_error _ | Otoml.Parse_error _ ->
    Error "An inherited Codex configuration could not be inspected safely."
  | Sys_error _ | Unix.Unix_error _ ->
    Error "The selected Codex connection could not be set up in its private home."
;;
