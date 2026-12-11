type client = Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp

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

let native_home ~runtime_root ~account_id ~client existing =
  let* account_home = match existing with
    | None -> new_home ~runtime_root ~account_id ~client
    | Some (Runtime_setup_accounts.Native_home {account_home}) ->
      (* Claude's keychain service hashes this spelling. Never canonicalize the
         returned identity, even when validating its physical owner. *)
      filesystem (fun () ->
        let* account_home = Runtime_account_home.of_string account_home in
        let* () = directory ~private_:false (Unix.realpath account_home) in
        Ok account_home)
  in Ok (Native {client; account_home})

let selected_native ~browser client ~account_home =
  filesystem (fun () ->
    let* account_home = Runtime_account_home.of_string account_home in
    let* () = directory ~private_:false (Unix.realpath account_home) in
    Ok { login = Native {client; account_home}; browser })

let login_of ~account_request ~runtime_root ~account_id ~client ~existing =
  match client with
  | Codex -> native_home ~runtime_root ~account_id ~client:Codex_home existing
  | Claude -> native_home ~runtime_root ~account_id ~client:Claude_home existing
  | Mistral_vibe ->
    let driver = Runtime_acp_client.Mistral_vibe in
    let* host =
      Runtime_account_access.authorize_host_for account_request (Runtime_account_access.Acp_client driver)
      |> Result.map_error Runtime_account_access.refusal_to_string
    in
    (match existing with
     | None -> Ok (Acp_keyring { driver; host })
     | Some (Runtime_setup_accounts.Native_home _) ->
       Error "The selected account belongs to another client transport.")
  | Kimi_code ->
    let driver = Runtime_acp_client.Kimi_code in
    let* host =
      Runtime_account_access.authorize_host_for account_request (Runtime_account_access.Acp_client driver)
      |> Result.map_error Runtime_account_access.refusal_to_string
    in
    (match existing with
     | None -> Ok (Acp_keyring { driver; host })
     | Some (Runtime_setup_accounts.Native_home _) ->
       Error "The selected account belongs to another client transport.")
  | Antigravity_acp ->
    let driver = Runtime_acp_client.Antigravity in
    let* host =
      Runtime_account_access.authorize_host_for account_request (Runtime_account_access.Acp_client driver)
      |> Result.map_error Runtime_account_access.refusal_to_string
    in
    (match existing with
     | None -> Ok (Acp_keyring { driver; host })
     | Some (Runtime_setup_accounts.Native_home _) ->
       Error "The selected account belongs to another client transport.")

let prepare ~account_request ~browser ~runtime_root ~account_id ~client ~existing =
  Result.map (fun login -> { login; browser })
    (login_of ~account_request ~runtime_root ~account_id ~client ~existing)

let home_dir t = match t.login with
  | Native {account_home; _} -> account_home
  | Acp_keyring _ ->
    Option.value (Env_config_core.raw_value_opt "HOME") ~default:"/"

let argv ~cli_path t = match t.login with
  | Native {client=Codex_home; _} -> [cli_path; "login"; "--device-auth"]
  | Native {client=Claude_home; _} -> [cli_path; "auth"; "login"]
  | Acp_keyring { driver = Runtime_acp_client.Mistral_vibe; _ } -> [cli_path; "--setup"]
  | Acp_keyring { driver = Runtime_acp_client.Kimi_code; _ } -> [cli_path; "login"]
  | Acp_keyring { driver = Runtime_acp_client.Antigravity; _ } -> [cli_path]
  | Acp_keyring { driver = Runtime_acp_client.Muse_code; _ } -> [cli_path; "login"]
  | Acp_keyring { driver = Runtime_acp_client.Grok_build; _ } -> [cli_path; "login"]

let client_environment = function
  | Native {client=Codex_home; account_home} ->
    Runtime_codex_app_server.login_environment ~account_home
    |> Result.map_error Runtime_codex_app_server.error_to_string
  | Native {client=Claude_home; account_home} ->
    Runtime_claude_code.login_environment ~account_home
    |> Result.map_error Runtime_claude_code.error_to_string
  | Acp_keyring { driver; _ } ->
    Ok
      (Runtime_acp_client.For_testing.build_environment
         ~base_env:(Unix.environment ())
         ~driver
         ~extra_strip_env:[])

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

let observe ~mgr ~clock ~cwd ~cli_path ~account_request t = match t.login with
  | Native {client=Codex_home; account_home} ->
    let* account = authorize ~account_request ~client:Codex ~account_home in
    let config = { (Runtime_codex_app_server.default_config ()) with cli_path } in
    let* result = Runtime_codex_app_server.probe_subscription ~mgr ~clock ~cwd ~account config
      |> Result.map_error Runtime_codex_app_server.error_to_string in
    (match result.subscription with
     | Runtime_codex_app_server.Chatgpt _ | Api_key -> Ok Authenticated
     | Provider_managed | Amazon_bedrock ->
       Error "Codex did not report authentication for this selected login account.")
  | Native {client=Claude_home; account_home} ->
    let* account = authorize ~account_request ~client:Claude_code ~account_home in
    let config = { (Runtime_claude_code.default_config ~cwd:account_home) with cli_path } in
    let* result = Runtime_claude_code.probe_subscription ~mgr ~clock ~cwd ~account config
      |> Result.map_error Runtime_claude_code.error_to_string in
    (match result.authentication with
     | Runtime_claude_code.Claude_ai | Api_key | OAuth_token -> Ok Authenticated
     | Third_party -> Error "Claude did not report authentication for this selected login account.")
  | Acp_keyring { driver; host = _ } ->
    let install_client, label = match driver with
      | Runtime_acp_client.Mistral_vibe -> Runtime_official_cli_install.Mistral_vibe, "Mistral Vibe"
      | Runtime_acp_client.Kimi_code -> Runtime_official_cli_install.Kimi_code, "Kimi Code"
      | Runtime_acp_client.Antigravity -> Runtime_official_cli_install.Antigravity, "Antigravity"
      | Runtime_acp_client.Muse_code -> Runtime_official_cli_install.Muse_code, "Muse Code"
      | Runtime_acp_client.Grok_build -> Runtime_official_cli_install.Grok_build, "Grok Build"
    in
    let* spawn_path =
      Runtime_official_cli_install.spawn_path install_client ~command:cli_path
      |> Result.map_error Runtime_official_cli_install.path_error_message
    in
    (match Process_eio.run_argv_with_status_split_or_refusal [ spawn_path; "--version" ] with
     | Ok (Unix.WEXITED 0, _, _) -> Ok Login_completed
     | Ok ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, _) | Error _ ->
       Error (label ^ " CLI did not report a healthy version after setup."))

let publish ~workspace ~integration_id ~cli_path t = match t.login with
  | Native {account_home; _} ->
    Runtime_setup_accounts.register_home ~workspace ~integration_id ~cli_path ~account_home
    |> Result.map_error Runtime_setup_accounts.error_message
  | Acp_keyring { driver; _ } ->
    let label = match driver with
      | Runtime_acp_client.Mistral_vibe -> "Mistral Vibe"
      | Runtime_acp_client.Kimi_code -> "Kimi Code"
      | Runtime_acp_client.Antigravity -> "Antigravity ACP"
      | Runtime_acp_client.Muse_code -> "Muse Code"
      | Runtime_acp_client.Grok_build -> "Grok Build"
    in
    Error (label ^ " stores credentials in the host OS keyring/CLI store and publishes no separate setup credential copy.")
