type client = Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp
[@@deriving enumerate]

let takes_key : client -> bool = function
  | Claude -> true
  | Codex | Mistral_vibe | Kimi_code | Antigravity_acp -> false

type native = Runtime_account_home_layout.client = Codex_home | Claude_home
type browser = Host_browser | Idle_command of string
type login =
  | Native of { client : native; account_home : string }
  | Acp_keyring of
      { driver : Runtime_acp_client.driver
      ; host : Runtime_account_access.host_account
      }
(* A login and the browser decided for its sign-in. Whatever makes a login
   takes the browser, so a sign-in that was refused one has no home made for
   it, and the child is handed the browser that was decided. *)
type t = { login : login; browser : browser }
type observation = Authenticated | Login_completed
open Result.Syntax

let filesystem action =
  try Eio_guard.run_in_systhread ~label:"setup-login-account-storage" action with
  | Unix.Unix_error _ | Sys_error _ -> Error "The selected private account directory is unavailable."

let directory = Runtime_account_home_folder.directory

let new_home ~runtime_root ~account_id ~client =
  filesystem (fun () -> Runtime_account_home_folder.make ~runtime_root ~account_id ~client)

let account_home_path ~runtime_root ~account_id ~client =
  let* native = match client with
    | Codex -> Ok Codex_home | Claude -> Ok Claude_home
    | Mistral_vibe -> Error "A Mistral Vibe login stores credentials in the host OS keyring and keeps no account home."
    | Kimi_code -> Error "A Kimi Code ACP login stores credentials in the host CLI store and keeps no account home."
    | Antigravity_acp -> Error "An Antigravity ACP login stores credentials in the host Antigravity CLI store and keeps no account home." in
  filesystem (fun () -> Runtime_account_home_layout.home ~runtime_root native ~account_id)

let account_home ~runtime_root ~account_id ~client =
  let* home = account_home_path ~runtime_root ~account_id ~client in
  filesystem (fun () ->
    let* () = directory ~private_:true home in
    Ok home)

type account = New_home | Declared_home of string | Host_store

let native_client = function
  | Codex_home -> Codex
  | Claude_home -> Claude

let installation : client -> Runtime_official_cli_install.client = function
  | Codex -> Codex
  | Claude -> Claude
  | Mistral_vibe -> Runtime_acp_client.install_client_of_driver Mistral_vibe
  | Kimi_code -> Runtime_acp_client.install_client_of_driver Kimi_code
  | Antigravity_acp -> Runtime_acp_client.install_client_of_driver Antigravity

let of_choice choice =
  Option.bind (Runtime_setup_spec.official_client choice) (fun selected ->
    List.find_opt (fun client -> installation client = selected) all_of_client)

let of_service : Runtime_service.t -> client option = function
  | Codex -> Some Codex
  | Claude_code -> Some Claude
  | Acp Mistral_vibe -> Some Mistral_vibe
  | Acp Kimi_code -> Some Kimi_code
  | Acp Antigravity -> Some Antigravity_acp
  | Acp (Muse_code | Grok_build) | Http _ -> None

let official_client : Runtime_service.t -> Runtime_official_cli_install.client option = function
  | Codex -> Some Codex
  | Claude_code -> Some Claude
  | Acp driver -> Some (Runtime_acp_client.install_client_of_driver driver)
  | Http _ -> None

type operator_refusal = Inherited_home | Unsupported_connection

(* A client writes a sign-in where it keeps its own login. An account given a
   credential of its own runs on something else, unless that is the very file
   agy keeps its login in. *)
let runs_on_its_clients_login (provider : Runtime_schema.provider) client =
  match provider.credentials, client with
  | None, (Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp) -> true
  | Some (File path), Antigravity_acp ->
    (match Sys.getenv_opt "HOME" with
     | None -> false
     | Some home -> String.equal path (Runtime_acp_profile.antigravity_host_credential ~home))
  | Some (File _), (Codex | Claude | Mistral_vibe | Kimi_code)
  | Some (Env _ | Inline _), (Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp) -> false

let operator_account ~declared client =
  let signs_in_there (provider : Runtime_schema.provider) =
    of_service (Runtime_schema.service_of_provider provider) = Some client
    && runs_on_its_clients_login provider client
  in
  match declared, client with
  | Some provider, _ when not (signs_in_there provider) -> Error Unsupported_connection
  | Some { Runtime_schema.account_home = Some home; _ }, (Claude | Codex) ->
    Ok (Declared_home home)
  | Some { Runtime_schema.account_home = None; _ }, (Claude | Codex) ->
    Error Inherited_home
  | None, (Claude | Codex) -> Ok New_home
  | (None | Some _), (Mistral_vibe | Kimi_code | Antigravity_acp) -> Ok Host_store

(* Claude's keychain service hashes this spelling. Never canonicalize the
   returned identity, even when validating its physical owner. *)
let declared_home account_home =
  filesystem (fun () ->
    let* account_home = Runtime_account_home.of_string account_home in
    let* () = directory ~private_:false (Unix.realpath account_home) in
    Ok account_home)

let native_home ~runtime_root ~account_id ~client account =
  let* account_home = match account with
    | New_home -> new_home ~runtime_root ~account_id ~client
    | Declared_home account_home -> declared_home account_home
    | Host_store -> Error "Codex and Claude Code keep their sign-in in an account home, not in the host store."
  in Ok (Native {client; account_home})

let selected_native ~browser client ~account_home =
  let* account_home = declared_home account_home in
  Ok { login = Native {client; account_home}; browser }

let host_keyring ~account_request ~driver account =
  match account with
  | Host_store ->
    let* host =
      Runtime_account_access.authorize_host_for account_request (Runtime_account_access.Acp_client driver)
      |> Result.map_error Runtime_account_access.refusal_to_string
    in
    Ok (Acp_keyring { driver; host })
  | New_home | Declared_home _ ->
    Error "An ACP client keeps its one sign-in in the host store, not in an account home."

let login_of ~account_request ~runtime_root ~account_id ~client ~account =
  match client with
  | Codex -> native_home ~runtime_root ~account_id ~client:Codex_home account
  | Claude -> native_home ~runtime_root ~account_id ~client:Claude_home account
  | Mistral_vibe -> host_keyring ~account_request ~driver:Runtime_acp_client.Mistral_vibe account
  | Kimi_code -> host_keyring ~account_request ~driver:Runtime_acp_client.Kimi_code account
  | Antigravity_acp -> host_keyring ~account_request ~driver:Runtime_acp_client.Antigravity account

let prepare ~account_request ~browser ~runtime_root ~account_id ~client ~account =
  Result.map (fun login -> { login; browser })
    (login_of ~account_request ~runtime_root ~account_id ~client ~account)

let home_dir t = match t.login with
  | Native {account_home; _} -> account_home
  | Acp_keyring _ ->
    Option.value (Env_config_core.raw_value_opt "HOME") ~default:"/"

let login_arguments : Runtime_official_cli_install.client -> string list = function
  | Codex -> ["login"; "--device-auth"]
  | Claude -> ["auth"; "login"]
  | Mistral_vibe -> ["--setup"]
  | Kimi_code | Muse_code | Grok_build -> ["login"]
  | Antigravity -> []

let terminal_command client =
  String.concat " " (Runtime_official_cli_install.name client :: login_arguments client)

let terminal_sign_in (provider : Runtime_schema.provider) =
  let service = Runtime_schema.service_of_provider provider in
  let left_to_a_terminal =
    match Option.map (operator_account ~declared:(Some provider)) (of_service service) with
    | None | Some (Error Inherited_home) -> true
    | Some (Ok (New_home | Declared_home _ | Host_store) | Error Unsupported_connection) -> false
  in
  if left_to_a_terminal then Option.map terminal_command (official_client service) else None

let argv ~cli_path t =
  let client = match t.login with
    | Native {client; _} -> installation (native_client client)
    | Acp_keyring {driver; _} -> Runtime_acp_client.install_client_of_driver driver
  in
  cli_path :: login_arguments client

let client_environment = function
  | Native {client=Codex_home; account_home} ->
    Runtime_codex_app_server.login_environment ~account_home
    |> Result.map_error Runtime_codex_app_server.error_to_string
  | Native {client=Claude_home; account_home} ->
    Runtime_claude_code.login_environment ~account_home
    |> Result.map_error Runtime_claude_code.error_to_string
  | Acp_keyring { driver; _ } ->
    Ok (Runtime_acp_client.official_client_environment ~driver ~extra_strip_env:[])

(* The variable that names the command an official client runs to open a
   link. Claude Code 2.1.326 runs the file it names, with the link as its one
   operand, in place of the opener of the system; the variables its
   documentation lists do not include it. The device-code sign-ins of Codex
   0.169.0 and Muse Code 1.4.20 print their link and started neither. *)
let browser_variable = "BROWSER"

(* POSIX [true] takes any operands, does nothing and exits 0. *)
let idle_command = "true"

let host_browser = Host_browser

(* The link Claude Code hands to the opener returns the
   approval to a port of this machine, so whoever approves it in a browser of
   this machine signs their own account in to the home of this login, whoever
   started the login. A child handed a command that opens nothing shows this
   machine nothing: the one who signs in opens the link the child prints and
   ends the sign-in as that client asks. Claude Code reads a code from its
   input; Codex and Muse Code take theirs on the page the link opens.

   A machine that has no such command refuses the sign-in here, and a login
   is made only with the answer ([prepare]). *)
let no_host_browser ?(getenv = Sys.getenv_opt) () =
  match
    Eio_guard.run_in_systhread ~label:"setup-login-browser-command" (fun () ->
      Executable_path.absolute_on_path ~getenv idle_command)
  with
  | None ->
    Error
      (Printf.sprintf
         "PATH holds no %s utility in an absolute directory, so this sign-in has no \
          command to give the official client in place of the browser of this machine."
         idle_command)
  | Some command -> Ok (Idle_command command)

let browser_command = function
  | Host_browser -> None
  | Idle_command command -> Some command

(* One binding, whatever the client's own environment carries: a client that
   reads the last of two would run the other one. *)
let handed browser environment =
  match browser with
  | Host_browser -> environment
  | Idle_command command ->
    let binding = browser_variable ^ "=" in
    let others =
      Array.to_list environment
      |> List.filter (fun entry -> not (String.starts_with ~prefix:binding entry))
    in
    Array.of_list ((binding ^ command) :: others)

let environment t = Result.map (handed t.browser) (client_environment t.login)

let is_pty t = match t.login with
  | Native _ -> false
  | Acp_keyring _ -> true

let authorize ~account_request ~client ~account_home =
  let* captured = Runtime_official_account.capture ~client ~declaration:(Some account_home) in
  Runtime_account_access.authorize account_request (Runtime_account_access.seal captured)
  |> Result.map_error Runtime_account_access.refusal_to_string

(* A login is complete only on an account the client signs in to. *)
let codex_signed_in :
    (Runtime_codex_app_server.probe_result, Runtime_codex_app_server.error) result ->
    (observation, string) result = function
  | Ok { subscription = Chatgpt _ | Api_key; user_agent = _ } -> Ok Authenticated
  | Ok { subscription = Provider_managed | Amazon_bedrock; user_agent = _ } ->
    Error "Codex did not report authentication for this selected login account."
  | Error error -> Error (Runtime_codex_app_server.error_to_string error)

let claude_signed_in :
    (Runtime_claude_code.subscription, Runtime_claude_code.error) result ->
    (observation, string) result = function
  | Ok { authentication = Claude_ai | Api_key | OAuth_token; _ } -> Ok Authenticated
  | Ok { authentication = Third_party; _ } ->
    Error "Claude did not report authentication for this selected login account."
  | Error error -> Error (Runtime_claude_code.error_to_string error)

let observe ~mgr ~clock ~cwd ~cli_path ~account_request t = match t.login with
  | Native { client = Codex_home; account_home } ->
    let* account = authorize ~account_request ~client:Codex ~account_home in
    let config = { (Runtime_codex_app_server.default_config ()) with cli_path } in
    codex_signed_in (Runtime_codex_app_server.probe_subscription ~mgr ~clock ~cwd ~account config)
  | Native { client = Claude_home; account_home } ->
    let* account = authorize ~account_request ~client:Claude_code ~account_home in
    let config = { (Runtime_claude_code.default_config ~cwd:account_home) with cli_path } in
    claude_signed_in (Runtime_claude_code.probe_subscription ~mgr ~clock ~cwd ~account config)
  | Acp_keyring { driver; host = _ } ->
    let install_client = Runtime_acp_client.install_client_of_driver driver in
    let* spawn_path =
      Runtime_official_cli_install.spawn_path install_client ~command:cli_path
      |> Result.map_error Runtime_official_cli_install.path_error_message
    in
    (match Process_eio.run_argv_with_status_split_or_refusal [ spawn_path; "--version" ] with
     | Ok (Unix.WEXITED 0, _, _) -> Ok Login_completed
     | Ok ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, _) | Error _ ->
       Error
         (Runtime_acp_client.driver_label driver
          ^ " CLI did not report a healthy version after setup."))

let publish ~workspace ~integration_id ~cli_path t = match t.login with
  | Native {account_home; _} ->
    Runtime_setup_accounts.register_home ~workspace ~integration_id ~cli_path ~account_home
    |> Result.map_error Runtime_setup_accounts.error_message
  | Acp_keyring { driver; _ } ->
    Error (Runtime_acp_client.driver_label driver ^ " stores credentials in the host OS keyring/CLI store and publishes no separate setup credential copy.")
