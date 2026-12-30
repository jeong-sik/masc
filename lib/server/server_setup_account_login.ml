module Http = Http_server_eio
module Session = Runtime_setup_login_session
module Client = Runtime_setup_login_client
module Receipt = Runtime_setup_login_receipt
open Result.Syntax
let person_prefix = "/api/v1/setup/accounts/login/"
let host_prefix = "/api/v1/setup/host-accounts/login/"

(* [code] is there for a case a screen tells apart by it. *)
let respond ?code ~status ~request reqd message =
  Http.Response.json_value ~status ~request ~extra_headers:["cache-control", "no-store"]
    (Server_refusal.json ?code message) reqd

let parse_terminal_size = function
  | None -> Ok None
  | Some (`Assoc [("rows", `Int rows); ("columns", `Int columns)])
  | Some (`Assoc [("columns", `Int columns); ("rows", `Int rows)]) ->
    (match Session.terminal_size ~rows ~columns with
     | Some size -> Ok (Some size)
     | None -> Error "terminal_size must be positive, fit the PTY, and contain at most 65536 cells.")
  | Some _ -> Error "terminal_size must contain integer rows and columns."

(* Whom a login signs in. *)
type subject =
  | Row of { integration_id : string; expected_scope_id : string option }
    (** The account runtime.toml declares under this id. *)
  | New_account of Runtime_service.t
    (** An account of a model service that no provider declares yet, whatever
        the names the declared ones have. *)

let parse body =
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields when List.length fields = List.length (List.sort_uniq String.compare (List.map fst fields))
      && List.for_all
           (fun (key, _) ->
             List.mem key ["integration_id"; "service"; "terminal_size"; "expected_scope_id"; "expected_revision"])
           fields ->
      let* terminal_size = parse_terminal_size (List.assoc_opt "terminal_size" fields) in
      let* expected_revision =
        if List.mem_assoc "expected_revision" fields then
          Result.map Option.some (Server_model_connection.expected_revision (`Assoc fields))
        else Ok None
      in
      let* expected_scope_id =
        match List.assoc_opt "expected_scope_id" fields with
        | None -> Ok None
        | Some (`String id) when id <> "" && String.trim id = id -> Ok (Some id)
        | Some _ -> Error "expected_scope_id must name the selected operator account."
      in
      (match
         List.assoc_opt "integration_id" fields, List.assoc_opt "service" fields, expected_scope_id
       with
       | Some (`String integration_id), None, _ when String.trim integration_id <> "" ->
         Ok (Row { integration_id; expected_scope_id }, terminal_size, expected_revision)
       | None, Some (`String service), None when String.trim service <> "" && Option.is_none expected_revision ->
         Ok (New_account (Runtime_service.of_name service), terminal_size, None)
       | _ -> Error "integration_id is required, or service for a new account.")
    | _ -> Error "Expected integration_id or service, with optional terminal_size. Only an account row accepts expected_scope_id or expected_revision."
  with Yojson.Json_error _ -> Error "Invalid login request."

let session_status = function
  | Session.Already_running | Not_running | Input_pending -> `Conflict
  | Not_found -> `Not_found
  | Invalid_input -> `Bad_request
  | Cancelled | Transport_failed | Process_failed _ | Interpreter_missing -> `Bad_gateway

let receipt_failure = "The private login recovery record could not be saved."
let account_failure = "The private login account could not be prepared."

let canonical_account_key path =
  try Ok (Fs_compat.realpath path) with
  | Unix.Unix_error _ | Sys_error _ -> Error account_failure

type person =
  { zone : Authz_zone.t
  ; user_id : Authz_types.User_id.t
  ; namespace : Authz_types.Account_home_namespace.t
  }

type owner =
  | Operator of { actor : string }
  | Person of person

(* The scope of the sessions and receipts of the caller. *)
let actor_of = function
  | Operator { actor } -> Session.Agent actor
  | Person { user_id; _ } -> Session.Person (Authz_types.User_id.to_string user_id)

(* The page of this server reads a person's stream from the same origin, so
   that stream names no origin it allows. The operator's stream only reflects
   origins admitted by the current request authority. *)
let stream_cors_headers owner request =
  match owner with
  | Person (_ : person) -> []
  | Operator { actor = (_ : string) } -> Server_auth.admitted_cors_headers request

(* A person signs in from another machine. A browser
   the client opened on this one would show their approval page to whoever
   sits here, and an approval made there signs that one's account in to the
   person's home ([Client.environment]). The operator's sign-in keeps what
   the client does at a terminal of this machine. *)
let sign_in_browser = function
  | Person (_ : person) -> Client.no_host_browser ()
  | Operator { actor = (_ : string) } -> Ok Client.host_browser

let private_child parent leaf =
  let path = Filename.concat parent leaf in
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  path

(* A person's account homes go under their namespace, which the admission
   fixed (design 4.1 and 5.4), so no other person's login reaches them. The two
   directories are made from the spelling of the layout. *)
let runtime_root_of ~base_path = function
  | Operator _ -> Ok (Common.masc_dir_from_base_path ~base_path)
  | Person { namespace; _ } ->
    let root = Runtime_account_home_layout.person_runtime_root ~base_path ~namespace in
    let accounts = Filename.dirname root in
    (try
       let accounts = private_child (Filename.dirname accounts) (Filename.basename accounts) in
       Ok (private_child accounts (Filename.basename root))
     with Unix.Unix_error _ | Sys_error _ -> Error account_failure)

let person_runtime_root person ~base_path = runtime_root_of ~base_path (Person person)

let ambient_home_refused =
  "This connection declares no account-home, so it uses the sign-in of the user \
   who runs the server. That user signs in with the client at a terminal of this \
   machine. To add an account, connect a new one."

(* The host store of an ACP client holds one login, so a login of a new account
   would sign the one that is connected in as somebody else. *)
let account_on_the_one_login (config : Runtime_schema.config) client =
  List.find_opt
    (fun provider ->
      Client.of_service (Runtime_schema.service_of_provider provider) = Some client)
    config.providers

let one_login_refused (holder : Runtime_schema.provider) =
  Printf.sprintf
    "This client keeps one login on a computer, and the account \"%s\" is connected on it. \
     To change who is signed in, log in again on that account."
    holder.display_name

(* Which account a login signs in to. An operator's login through a provider
   runtime.toml declares is the account of that provider: the home it
   declares, or the host store of an ACP client. A provider that declares no
   home uses the sign-in of the server's user, which this login does not
   change. A person always makes a new account. *)
let account_of owner (config : Runtime_schema.config) subject client =
  let operator_account declared =
    Client.operator_account ~declared client
    |> Result.map_error (function
      | Client.Inherited_home -> ambient_home_refused
      | Client.Unsupported_connection ->
        Server_runtime_setup_actions.error_message Unsupported_connection)
  in
  match owner, subject with
  | Operator _, Row { integration_id; expected_scope_id = _ } ->
    (match Runtime_schema.provider_of_id config integration_id with
     | None -> Error (Server_runtime_setup_actions.error_message Invalid_request)
     | Some _ as declared -> operator_account declared)
  | Operator _, New_account _ ->
    let* account = operator_account None in
    (match account, account_on_the_one_login config client with
     | Client.Host_store, Some holder -> Error (one_login_refused holder)
     | Client.Host_store, None | (New_home | Declared_home _), (None | Some _) -> Ok account)
  | Person _, (Row _ | New_account _) ->
    match client with
    | Client.Codex | Client.Claude -> Ok Client.New_home
    | Client.Mistral_vibe | Client.Kimi_code | Client.Antigravity_acp -> Ok Client.Host_store

(* What a confirmed login leaves behind. An operator's account is published to
   the setup registry, from which setup selects it (except OS-keyring ACP
   clients, which store credentials in the host OS keyring/CLI store and emit
   [Receipt.Keyring_host]). A person's account is linked to them in the
   authorization log, and the registry, which has no owner, does not hear of
   it. *)
let initial_account_for_login owner client ~base_path ~integration_id ~cli_path home =
  match owner, client with
  | Operator _, (Client.Mistral_vibe | Client.Kimi_code | Client.Antigravity_acp) ->
    Ok Receipt.Keyring_host
  | Operator _, (Codex | Claude) ->
    Client.publish ~workspace:base_path ~integration_id ~cli_path home
    |> Result.map (fun reference -> Receipt.Published reference)
  | Person _, (Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp) ->
    Ok Receipt.Unselected
;;

let finish owner ~client ~base_path ~integration_id ~cli_path ~login_id home =
  match owner, client with
  | Operator _, (Client.Mistral_vibe | Client.Kimi_code | Client.Antigravity_acp) ->
    Ok Receipt.Keyring_host
  | Operator _, (Client.Codex | Client.Claude) ->
    Client.publish ~workspace:base_path ~integration_id ~cli_path home
    |> Result.map (fun reference -> Receipt.Published reference)
    |> Result.map_error (fun _ -> "The selected account could not be published. Retry account recovery.")
  | Person { zone; user_id; namespace = _ },
    (Client.Codex | Client.Claude | Client.Mistral_vibe
     | Client.Kimi_code | Client.Antigravity_acp) ->
    let* provider_account_id =
      Authz_types.Provider_account_id.of_string login_id
      |> Result.map_error (fun _ -> account_failure) in
    let* integration_id =
      Authz_types.Integration_id.of_string integration_id
      |> Result.map_error (fun _ -> account_failure) in
    Authz_provider_account.link zone ~user_id ~provider_account_id ~integration_id
    |> Result.map (fun () -> Receipt.Linked)
    |> Result.map_error (fun error ->
      "The account was not linked to you: " ^ Authz_provider_account.error_to_string error)

let auth_hint_sse_event ~login_id = function
  | Session.Auth_url { url } ->
    "auth_url", `Assoc [ "login_id", `String login_id; "url", `String url ]
  | Session.Device_code { code; verification_uri } ->
    let uri_field =
      match verification_uri with
      | Some uri -> [ "verification_uri", `String uri ]
      | None -> []
    in
    "device_code", `Assoc ([ "login_id", `String login_id; "code", `String code ] @ uri_field)

let auth_hint_sender ~login_id ~send hint =
  let event, payload = auth_hint_sse_event ~login_id hint in
  send event payload

(* The account of a row, as the runtimes on it name it. *)
let account_of_row (config : Runtime_schema.config) ~integration_id =
  Option.bind (Runtime_schema.provider_of_id config integration_id)
    Runtime_credential_selection.account_scope

(* An operator's login through a provider's row replaces the credential in the
   home that row names. Once the client reports the account signed in, a
   refusal of the replaced credential no longer blocks it. Signing in says
   nothing about credits or a usage window, so those refusals wait for an
   answered call. A person's login and a login of a new account make a new
   home, and an ACP client reports no account. *)
let note_signed_in owner config subject ~asked_at (observed : Client.observation) =
  match owner, subject, observed with
  | Operator _, Row { integration_id; expected_scope_id = _ }, Authenticated ->
    Option.iter
      (fun scope -> Runtime_credential_refusal.note_answered_at ~answered_at:asked_at ~scope)
      (account_of_row config ~integration_id)
  | Operator _, New_account _, Authenticated
  | Operator _, (Row _ | New_account _), Login_completed
  | Person _, (Row _ | New_account _), (Authenticated | Login_completed) -> ()

(* Runtime accounts may still describe an older in-memory configuration
   when the provider has changed on disk. Bind an account-row request to
   the selected location before resolving any executable or starting login.
   So an operator always says which one was selected. A screen that says none
   saw a row without an account, and one that has an account by now is
   another. *)
let check_selection ~owner ~config subject =
  match owner, subject with
  | (Operator _ | Person _), New_account _ | Person _, Row { expected_scope_id = None; _ } ->
    Ok ()
  | Person _, Row { expected_scope_id = Some _; _ } ->
    Error (`Bad_request, "An operator account cannot select a personal login.", None)
  | Operator _, Row { integration_id; expected_scope_id } ->
    let current =
      Option.map Runtime_quota_window.scope_id (account_of_row config ~integration_id)
    in
    if Option.equal String.equal expected_scope_id current then Ok ()
    else
      Error
        ( `Conflict
        , "The selected account changed. Refresh Accounts and select it again."
        , Some Server_refusal.Code.(Runtime_config Runtime_account_changed) )

let start ~owner ~base_path ~body request reqd =
  let actor = actor_of owner in
  let bad_request message = `Bad_request, message, None in
  let target_error error =
    let open Server_runtime_setup_actions in
    let status = match error with
      | Executable_path_unavailable (_ : Runtime_official_cli_install.path_error) -> `Service_unavailable
      | Invalid_request | Configuration_unavailable _ | Unsupported_connection -> `Bad_request
    in
    status, error_message error, None
  in
  let prepared =
    let* subject, terminal_size, expected = parse body |> Result.map_error bad_request in
    let* config, revision = Server_runtime_setup_actions.config_with_revision ~base_path
      |> Result.map_error target_error in
    let* () =
      match owner, expected with
      | (Person _ | Operator _), None -> Ok ()
      | Person _, Some _ -> Error (bad_request "Only a host account can select a settings revision.")
      | Operator _, Some selected ->
        if Runtime_config_projection.equal_config_source_revision selected revision then Ok ()
        else Error
          ( `Conflict
          , "The model settings changed. Refresh Accounts and select the login again."
          , Some Server_refusal.Code.Revision_conflict )
    in
    let* () = check_selection ~owner ~config subject in
    let* target = match owner, subject with
      | Person _, New_account _ -> Error (bad_request "integration_id is required.")
      | Person _, Row { integration_id; expected_scope_id = _ } ->
        Person_login_target.person_target config ~integration_id
        |> Result.map_error (function
          | Person_login_target.No_login error -> target_error error
          | Person_login_target.(Invalid_integration | Not_declared
            | Host_keyring_without_owner _) as refusal ->
            bad_request (Person_login_target.person_refusal_message refusal))
      | Operator _, Row { integration_id; expected_scope_id = _ } ->
        Server_runtime_setup_actions.login_target_of_config config ~integration_id
        |> Result.map_error target_error
      | Operator _, New_account service ->
        Server_runtime_setup_actions.login_target_of_service service
        |> Result.map_error target_error in
    let Server_runtime_setup_actions.{client; cli_path; spawn_path} = target in
    let* selection = account_of owner config subject client |> Result.map_error bad_request in
    Ok (config, subject, client, cli_path, spawn_path, selection, terminal_size)
  in
  match prepared, Eio_context.get_env_opt () with
  | Error (status, message, code), _ -> respond ?code ~status ~request reqd message
  | Ok _, None -> respond ~status:`Service_unavailable ~request reqd "Login requires the server process environment."
  | Ok (config, subject, client, cli_path, spawn_path, selection, terminal_size), Some env ->
    let integration_id = match subject with
      | Row { integration_id; expected_scope_id = _ } -> integration_id
      | New_account service -> Runtime_service.name service in
    (* Two logins of one declared home share a key, so the second is refused
       while the first runs. A new home has no home yet to share; its key is
       bound to the home once [Client.prepare] makes it. *)
    let account_key = match selection with
      | Client.Declared_home account_home -> canonical_account_key account_home
      | New_home | Host_store -> Ok (Auth.generate_token ()) in
    let result = match account_key with
    | Error message -> respond ~status:`Service_unavailable ~request reqd message; Ok ()
    | Ok account_key -> Session.with_session ~workspace:base_path ~actor ~account_key (fun session ->
      let prepared =
        (* A sign-in this machine has no browser command for is refused
           here. The home is made only with the answer. *)
        let* browser = sign_in_browser owner in
        let* runtime_root = runtime_root_of ~base_path owner in
        (* A person signs in to their own account, which the log links to
           them only once the check is done. *)
        let* account_request = match owner with
          | Operator _ -> Ok Runtime_account_access.Operator_call
          | Person { user_id; _ } ->
            Authz_types.Provider_account_id.of_string (Session.id session)
            |> Result.map (fun provider_account_id ->
              Runtime_account_access.Own_account { user_id; provider_account_id })
            |> Result.map_error (fun _ -> account_failure) in
        let* home = Client.prepare ~account_request ~browser ~runtime_root
          ~account_id:(Session.id session) ~client ~account:selection in
        let* () =
          let* account_key = canonical_account_key (Client.home_dir home) in
          Session.bind_account session ~account_key
          |> Result.map_error Session.error_message in
        let* child_env = Client.environment home in
        let* account =
          initial_account_for_login owner client ~base_path ~integration_id ~cli_path home
        in
        let receipt = { Receipt.login_id = Session.id session; integration_id;
          account; status = Receipt.Running } in
        let* () = Receipt.save ~workspace:base_path ~actor receipt
          |> Result.map_error (fun _ -> receipt_failure) in
        Ok (home, child_env, receipt, account_request) in
      match prepared with
      | Error detail ->
        (* The caller is told only that the account was not prepared. Why is
           the operator's to read: a sign-in that is refused for the state of
           this machine stays refused until the operator changes it. *)
        Log.Server.warn "Setup login was not prepared: %s" detail;
        respond ~status:`Service_unavailable ~request reqd account_failure; Ok ()
      | Ok (home, child_env, initial_receipt, account_request) ->
        let receipt = ref initial_receipt in
        let headers = Httpun.Headers.of_list
          (Server_sse_headers.stream No_store
            @ stream_cors_headers owner request) in
        (* The login runs inside this handler, so a switch of its own holds
           the response's keepalive: a sign-in waits quietly for the person,
           and the keepalive is what tells an HTTP/1.1 response that they
           closed the window. It ends with the login. *)
        Eio.Switch.run @@ fun login_sw ->
        let response = Server_sse_response.respond ~sw:login_sw ~clock:(Eio.Stdenv.clock env)
          ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
          reqd (Httpun.Response.create ~headers `OK) in
        let is_closed () = Server_sse_response.is_closed response in
        (* A response that did not take the frame is closed, so [is_closed]
           reports it and the login ends there. *)
        let send event json =
          match Server_sse_response.send response
            (Sse_wire.format_event_yojson ~event_type:event json) with
          | Server_sse_response.Written | Closed | Stalled -> () in
        let save next = Eio.Cancel.protect (fun () ->
          let* () = Receipt.save ~workspace:base_path ~actor next
            |> Result.map_error (fun _ -> receipt_failure) in
          receipt := next; Ok ()) in
        let observe () =
          let clock = Eio.Stdenv.clock env in
          let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock
            ~grace_seconds:Process_eio.child_exit_grace_seconds in
          Client.observe ~mgr ~clock
            ~cwd:Eio.Path.(Eio.Stdenv.fs env / Client.home_dir home) ~cli_path:spawn_path
            ~account_request home in
        (* Native homes were published before spawn, and a keyring login
           publishes none, so an ended login keeps the account it started with. *)
        let recover status = save { !receipt with status } in
        (* The official client rewrites its credential file however the login
           ends, a cancelled one included, and the models panes draw the
           account emails those files hold. *)
        let credentials_rewritten () =
          Workspace_dataset_event.announce Workspace_dataset_event.Account_emails in
        Server_sse_response.close_after response (fun () ->
          let login_id = Session.id session in
          let on_ready () = send "started" (Receipt.to_json !receipt) in
          let on_output = function
            | Session.Piped (pipe, text) ->
              let stream = match pipe with Session.Stdout -> "stdout" | Stderr -> "stderr" in
              send "output" (`Assoc ["stream", `String stream; "text", `String text])
            | Screen text -> send "screen" (`Assoc ["text", `String text]) in
          let on_auth_hint = auth_hint_sender ~login_id ~send in
          let on_input_ready () = send "input_ready" (`Assoc []) in
          let completed =
            try
              Session.monitor session ~env ~is_closed (fun () ->
                let* () = Session.run ~on_auth_hint ?terminal_size
                  session ~env ~child_env ~cwd:(Client.home_dir home)
                  ~argv:(Client.argv ~cli_path:spawn_path home) ~terminal:(Client.is_pty home)
                  ~is_closed ~on_ready ~on_output ~on_input_ready
                  |> Result.map_error (fun error ->
                    let status = match error with
                      | Session.Cancelled -> Receipt.Cancelled
                      | Already_running | Not_found | Not_running | Input_pending
                      | Invalid_input | Transport_failed | Process_failed _
                      | Interpreter_missing -> Receipt.Failed in
                    status, Session.error_message error) in
                (* A refusal noted while the client answers can be of the
                   new credential, so only the ones from before end. *)
                let asked_at = Time_compat.now () in
                let* observed = observe () |> Result.map_error (fun detail ->
                  (* The caller is told only that the account was not
                     confirmed. Why is the operator's to read: the detail
                     can name a path of the server (issue #50018), and it
                     can hold what the client wrote to stderr, as the
                     detail of a verification does ([log_detail]). *)
                  Log.Server.warn "Setup login %s was not confirmed: %s" (Session.id session) detail;
                  Receipt.Failed, "The official client did not confirm the selected account. Retry login or verify the account.") in
                note_signed_in owner config subject ~asked_at observed;
                let* account = finish owner ~client ~base_path ~integration_id ~cli_path
                    ~login_id:(Session.id session) home
                  |> Result.map_error (fun message -> Receipt.Failed, message) in
                save { !receipt with account; status = Receipt.Complete observed }
                |> Result.map_error (fun message -> Receipt.Failed, message))
            with Eio.Cancel.Cancelled _ as exn ->
              Eio.Cancel.protect (fun () ->
                match !receipt.status with
                | Receipt.Complete _ -> ()
                | Running | Failed | Cancelled | Interrupted ->
                  (match recover Receipt.Interrupted with
                   | Ok () -> ()
                   | Error _ -> Log.Server.warn "Setup login interruption receipt could not be saved");
                credentials_rewritten ());
              raise exn in
          (match !receipt.status, completed with
           | Receipt.Complete _, _ ->
             (match owner with
              | Operator _ ->
                Completion_authority_agent.clear_verifier_lane_blocked ();
                ignore (Completion_authority_agent.request_active_sweep ())
              | Person _ -> ());
             Log.Server.info "Setup login %s completed" (Session.id session);
             send "complete" (Receipt.to_json !receipt)
           | (Running | Failed | Cancelled | Interrupted), outcome ->
             let status, message = match outcome with
               | Error Session.Cancelled -> Receipt.Cancelled, Session.error_message Session.Cancelled
               | Error
                   ((Session.Already_running | Session.Not_found | Session.Not_running
                    | Session.Input_pending | Session.Invalid_input
                    | Session.Transport_failed | Session.Process_failed _
                    | Session.Interpreter_missing) as error) ->
                 Receipt.Failed, Session.error_message error
               | Ok (Error (status, message)) -> status, message
               | Ok (Ok ()) -> Receipt.Failed, receipt_failure in
             let recovered = Eio.Cancel.protect (fun () -> recover status) in
             let message = match recovered with Ok () -> message | Error _ -> receipt_failure in
             Log.Server.info "Setup login %s did not complete: %s" (Session.id session) message;
             let fields = match Receipt.to_json !receipt with `Assoc fields -> fields | _ -> [] in
             send "error" (`Assoc (("message", `String message) :: fields)));
          credentials_rewritten ();
          Ok ())) in
    (match result with
     | Ok () -> ()
     | Error error -> respond ~status:(session_status error) ~request reqd (Session.error_message error))

let prefix_of_owner = function
  | Operator { actor = (_ : string) } -> host_prefix
  | Person (_ : person) -> person_prefix

let status ~owner ~base_path request reqd =
  let actor = actor_of owner in
  let prefix = prefix_of_owner owner in
  let path = Uri.path (Uri.of_string request.Httpun.Request.target) in
  let result = match Server_utils.extract_path_param ~prefix path with
    | None -> Error Receipt.Not_found
    | Some login_id -> Receipt.load ~workspace:base_path ~actor ~login_id in
  match result with
  | Error Receipt.Not_found -> respond ~status:`Not_found ~request reqd "This login session is not available in this workspace."
  | Error Unavailable -> respond ~status:`Service_unavailable ~request reqd receipt_failure
  | Ok receipt ->
    let receipt = match receipt.status with
      | Receipt.Running when not (Session.is_active ~workspace:base_path ~actor ~login_id:receipt.login_id) ->
        {receipt with status = Receipt.Interrupted}
      | Running | Complete _ | Failed | Cancelled | Interrupted -> receipt in
    Http.Response.json_value ~request ~extra_headers:["cache-control", "no-store"]
      (Receipt.to_json receipt) reqd

let control ~owner ~base_path ~body request reqd =
  let actor = actor_of owner in
  let prefix = prefix_of_owner owner in
  let path = Uri.path (Uri.of_string request.Httpun.Request.target) in
  let suffix = Server_utils.extract_path_param ~prefix path in
  let result = match suffix with
    | Some suffix ->
      (match String.split_on_char '/' suffix with
       | [login_id; "input"] ->
         let* input = try Session.input_of_json (Yojson.Safe.from_string body)
           with Yojson.Json_error _ -> Error Session.Invalid_input in
         let* () = Session.submit ~workspace:base_path ~actor ~login_id input in
         Ok (login_id, "input")
       | [login_id; "cancel"] ->
         let empty = if body = "" then true else
           try match Yojson.Safe.from_string body with `Assoc [] -> true | _ -> false
           with Yojson.Json_error _ -> false in
         if not empty then Error Session.Invalid_input
         else
           let* () = Session.cancel ~workspace:base_path ~actor ~login_id in
           Ok (login_id, "cancel")
       | _ -> Error Session.Invalid_input)
    | None -> Error Session.Invalid_input in
  match result with
  | Ok (login_id, action) ->
    Http.Response.json_value ~status:`Accepted ~request ~extra_headers:["cache-control", "no-store"]
      (`Assoc ["accepted", `Bool true; "login_id", `String login_id; "action", `String action]) reqd
  | Error error -> respond ~status:(session_status error) ~request reqd (Session.error_message error)

(* ---- a person's account, called once (plan D1-6a), and its Runtime (plan D1) ---- *)

module Verification = Runtime_verification_account
module Effort = Llm_provider.Reasoning_effort

let verify_request body =
  let* { Verification.provider_account_id; model; effort; thinking } =
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> Error "Invalid verification request."
    | json -> Verification.request_of_json json in
  let* effort =
    match effort with
    | None -> Ok None
    | Some label ->
      (match Effort.of_string label with
       | Some _ as effort -> Ok effort
       | None ->
         Error (Printf.sprintf "%S is not an effort. Expected one of %s." label Effort.values_for_log)) in
  Ok (provider_account_id, { Authz_runtime_event.model; effort; thinking })

let unknown_account = "No account of yours has this id."

type chosen =
  | Asked_for of Authz_runtime_event.asked
  | Recorded of Authz_types.Runtime_id.t

type prepared =
  { provider_account_id : Authz_types.Provider_account_id.t
  ; runtime_id : Authz_types.Runtime_id.t
  ; runtime : Runtime_instance.t
  }

type runtime_error =
  | Refused of [ `Bad_request | `Not_found | `Service_unavailable ] * string
  | Key_unusable of Runtime_api_key_file.read_error

let key_unusable_message = function
  | Runtime_api_key_file.Key_missing ->
    "The key of this account is not on this server. Replace the key of the account."
  | Runtime_api_key_file.Key_unreadable (_ : Runtime_api_key_file.unreadable) ->
    "This server cannot read the key of this account. Replace the key of the account. If the \
     answer stays the same, tell the person who runs this server."

(* Why the key file gave no key names no path and nothing of the key, and the
   person is told only the code, so it goes to the server log. *)
let key_unusable id reason =
  Log.Server.warn "The key of the account %s was not read: %s"
    (Authz_types.Provider_account_id.to_string id)
    (Runtime_api_key_file.read_error_to_string reason);
  Key_unusable reason

(* The diagnostic of a runtime that does not load can name a path of the
   server, so it goes to the server log (issue #50018). The other errors name
   the provider, what the person asked for, and the setting that decides on it. *)
let template_error id (error : Runtime_account_runtime.error) =
  match error with
  | Runtime_account_runtime.Not_made (Runtime_person_template.Not_materialized _) ->
    Log.Server.warn "Account runtime did not load: %s" (Runtime_account_runtime.error_to_string error);
    Refused (`Bad_request, "This server cannot call this model with this account now.")
  | Runtime_account_runtime.Not_made
      (Runtime_person_template.Template_not_declared _ | Runtime_person_template.Refused _) ->
    Refused (`Bad_request, Runtime_account_runtime.error_to_string error)
  | Runtime_account_runtime.Key_missing -> key_unusable id Runtime_api_key_file.Key_missing
  | Runtime_account_runtime.Key_unreadable why ->
    key_unusable id (Runtime_api_key_file.Key_unreadable why)

(* The state a route of a person decides on. A zone that cannot be trusted
   gives none, and the route answers a 503. *)
let trusted_state person =
  match Authz_zone.read person.zone with
  | Ok trusted -> Ok (trusted :> Authz_zone.snapshot).Authz_zone.state
  | Error uncertain -> Error (`Service_unavailable, Login_routes.zone_uncertain_message uncertain)

(* What a request is told while another call of its account runs
   ([Runtime_account_call.one_call_of]). *)
let call_running = "A call of this account is running."

(* The account of the person among the accounts of [state]. An account of
   another person is answered as one that does not exist (design 4.2: an id
   grants nothing). *)
let own_account person (state : Authz_state.t) id =
  match Authz_provider_account_state.find state.Authz_state.provider_accounts id with
  | Some account when Authz_types.User_id.equal account.Authz_provider_account_state.owner person.user_id ->
    Ok account
  | Some _ | None -> Error (Refused (`Not_found, unknown_account))

(* Asked before the call of an account is taken, so whether a call of
   another person's account runs is not told. *)
let owned person id =
  let* state = trusted_state person
    |> Result.map_error (fun (status, message) -> Refused (status, message)) in
  Result.map (fun (_ : Authz_provider_account_state.account) -> ()) (own_account person state id)

let key_account_home_kind_at ~base_path ~integration_id =
  match
    Option.bind
      (Result.to_option (Server_runtime_setup_actions.config ~base_path))
      (fun config ->
        Runtime_schema.provider_of_id config (Authz_types.Integration_id.to_string integration_id))
  with
  | Some
      { Runtime_schema.api_format =
          Runtime_schema.(
            Messages_api
            | Chat_completions_api
            | Ollama_api
            | Gemini_api
            | Vertex_gemini_api)
      ; _
      } -> Runtime_key_account_files.No_home
  | Some
      { Runtime_schema.api_format =
          Runtime_schema.(
            Codex_app_server_runtime
            | Claude_code_runtime
            | Acp_runtime)
      ; _
      }
  | None -> Runtime_key_account_files.Claude_home

let account_template (account : Authz_provider_account_state.account) =
  match account.kind with
  | Key { integration_id; generation = _ } | Login { integration_id } ->
    Authz_types.Integration_id.to_string integration_id

let person_image_identity ~config ~(state : Authz_state.t) ~owner ~keeper_id =
  let open Option.Syntax in
  let* keeper = Authz_keeper_state.find state.keepers ~owner keeper_id in
  let* runtime_id = keeper.runtime in
  let* runtime = Authz_runtime_state.find state.runtimes runtime_id in
  let* account = Authz_provider_account_state.find state.provider_accounts runtime.provider_account_id in
  if not (Authz_types.User_id.equal owner runtime.owner && Authz_types.User_id.equal owner account.owner)
  then None
  else
    match account.kind with
    | Login _ -> None
    | Key { integration_id; generation = _ } ->
      let template = Authz_types.Integration_id.to_string integration_id in
      let* provider = Runtime_schema.provider_of_id config template in
      if not (Runtime_account_runtime.http_provider_takes_key provider) then None
      else
        let* assigned = Runtime_person_template.of_person_template config ~template
            ~provider_account_id:runtime.provider_account_id ~integration_id ~account_home:None
            ~runtime_id runtime.asked |> Result.to_option in
        Option.map Keeper_generate_image.target_identity (Keeper_generate_image.private_image_target assigned)

(* The account of the call and the chosen runtime on its home (or with no CLI
   home for HTTP provider key accounts). The record that linked the
   account says what it runs on. A login account is of the integration its
   login receipt names. A key account is of the integration its record names,
   and its key is the file of the generation the records say (RFC
   a-persons-api-key-is-their-own-provider-account 3.5 and 3.9).

   It takes the call of the account, so the records of
   the account and its key file are read inside that call. The files of an
   account change only inside its call too, so a runtime is never made on a
   key that a removal or a replacement was taking away. *)
let person_runtime in_call person ~base_path chosen =
  let id = Runtime_account_call.account in_call in
  let provider_account_id = Authz_types.Provider_account_id.to_string id in
  let refused result =
    Result.map_error (fun (status, message) -> Refused (status, message)) result in
  let unavailable result =
    Result.map_error (fun message -> Refused (`Service_unavailable, message)) result in
  let setup result = Result.map_error (fun error ->
    Refused (`Bad_request, Server_runtime_setup_actions.error_message error)) result in
  let* state = trusted_state person |> refused in
  let* account = own_account person state id in
  let* asked =
    match chosen with
    | Asked_for asked -> Ok asked
    | Recorded runtime_id ->
      (match Authz_runtime_state.find state.Authz_state.runtimes runtime_id with
       | Some runtime when Authz_types.Provider_account_id.equal runtime.provider_account_id id ->
         Ok runtime.asked
       | Some _ | None -> Error (Refused (`Bad_request, "This account has no checked model of this id."))) in
  let template = account_template account in
  let* config = Server_runtime_setup_actions.config ~base_path |> setup in
  let* runtime_root = runtime_root_of ~base_path (Person person) |> unavailable in
  let provider_opt = Runtime_schema.provider_of_id config template in
  let official_runtime ~account_home ~account =
    Runtime_account_runtime.of_template config ~template ~provider_id:provider_account_id
      ~account_home:(Some account_home) ~account asked
    |> Result.map_error (template_error id) in
  let official_login () =
    let* client, _ =
      Server_runtime_setup_actions.login_declaration_of_config config ~integration_id:template |> setup in
    let* account_home =
      Client.account_home ~runtime_root ~account_id:provider_account_id ~client |> unavailable in
    official_runtime ~account_home ~account:Runtime_account_runtime.Login in
  let official_key ~generation =
    let* client, _ =
      Server_runtime_setup_actions.login_declaration_of_config config ~integration_id:template |> setup in
    (* The key is read before the home is looked at. A process that died
       between the record of the account and its files left neither, and
       that account answers that its key is missing (the same RFC, 3.3). *)
    let* key_file =
      Runtime_account_home_layout.key_file ~runtime_root ~account_id:id ~generation |> unavailable in
    let* account_home =
      Client.account_home_path ~runtime_root ~account_id:provider_account_id ~client |> unavailable in
    let* runtime =
      official_runtime ~account_home ~account:(Runtime_account_runtime.Key { key_file }) in
    let* (_ : string) =
      Client.account_home ~runtime_root ~account_id:provider_account_id ~client |> unavailable in
    Ok runtime in
  let* runtime =
    match account.Authz_provider_account_state.kind with
    | Authz_provider_account_state.Login { integration_id = _ } -> official_login ()
    | Authz_provider_account_state.Key { integration_id = _; generation } ->
      (match provider_opt with
       | None -> official_key ~generation
       | Some provider ->
         (match provider.Runtime_schema.api_format with
          | Runtime_schema.Messages_api
          | Runtime_schema.Chat_completions_api
          | Runtime_schema.Ollama_api
          | Runtime_schema.Gemini_api
          | Runtime_schema.Vertex_gemini_api ->
            if Runtime_account_runtime.http_provider_takes_key provider then
              let* key_file =
                Runtime_account_home_layout.key_file ~runtime_root ~account_id:id ~generation |> unavailable in
              Runtime_account_runtime.of_template config ~template ~provider_id:provider_account_id
                ~account_home:None ~account:(Runtime_account_runtime.Key { key_file }) asked
              |> Result.map_error (template_error id)
            else
              setup (Error Server_runtime_setup_actions.Unsupported_connection)
          | Runtime_schema.Codex_app_server_runtime
          | Runtime_schema.Claude_code_runtime
          | Runtime_schema.Acp_runtime -> official_key ~generation)) in
  let* runtime_id =
    match chosen with
    | Recorded runtime_id -> Ok runtime_id
    | Asked_for (_ : Authz_runtime_event.asked) ->
      (* Checked before the call, so a model that makes no Runtime id is not
         called for two minutes first. *)
      Authz_types.Runtime_id.of_string runtime.Runtime_instance.id
      |> Result.map_error (fun _ -> Refused (`Bad_request, "The name of this model makes no valid id. Choose another model.")) in
  let runtime = { runtime with Runtime_instance.id = Authz_types.Runtime_id.to_string runtime_id } in
  Ok { provider_account_id = id; runtime_id; runtime }

let runtime_failure = "The model of this account could not be recorded."

(* What the Self grant of a verified Runtime allows: its owner's turns read
   state, call the model and use tools (user decision 2026-11-09, plan D2).
   A turn is decided against this set, never against a default in code. *)
let verified_runtime_effects =
  Authz_types.Effect.(Set.of_list [ Read_state; Invoke_model; Use_tool ])

(* The Runtime an earlier check made. Two questions can spell one id ("m-high",
   and "m" at the effort high), and an id names one of them. It is looked up
   before the call, so nobody waits for an answer that could not be recorded. *)
let recorded_runtime person ~asked { provider_account_id; runtime_id; runtime = _ } =
  let* state = trusted_state person in
  match Authz_runtime_state.find state.Authz_state.runtimes runtime_id with
  | None -> Ok None
  | Some { Authz_runtime_state.owner; provider_account_id = account; asked = recorded
         ; self_grant = _; self_effects = _ } ->
    if not (Authz_types.User_id.equal owner person.user_id
            && Authz_types.Provider_account_id.equal account provider_account_id)
    then Error (`Conflict, "Another account has a model of this id.")
    else if Authz_runtime_event.equal_asked recorded asked then Ok (Some Verification.Existing)
    else Error (`Conflict, "A model of this account has the same id and asks for something else.")

(* The person's account answered and called a tool, so what it was asked for is
   a Runtime of theirs, with its Self grant (plan D1). *)
let make_runtime person ~asked { provider_account_id; runtime_id; runtime = _ } =
  match Authz_runtime.make person.zone ~user_id:person.user_id ~provider_account_id ~runtime_id ~asked
          ~self_effects:verified_runtime_effects ~draw:Auth.generate_token with
  | Ok (_ : Authz_types.Grant_id.t) -> Ok Verification.Made
  | Error error ->
    Log.Server.warn "Runtime %s was not recorded: %s"
      (Authz_types.Runtime_id.to_string runtime_id) (Authz_write.error_detail error);
    Error (`Service_unavailable, runtime_failure)

(* The detail of a failure can name a path of the server, so it goes to the
   server log and the person gets the code and the message (issue #50018). *)
let log_detail (result : Runtime_verification.result) =
  match Option.bind result.Runtime_verification.failure Runtime_verification.failure_detail with
  | Some detail -> Log.Server.warn "Account verification %s failed: %s" result.runtime_id detail
  | None -> ()

let call ~env ~person prepared =
  (* macOS TMPDIR sits under the /var -> /private/var symlink, and a runtime
     root must be its own realpath, as the runtime-verify command has it. *)
  match Runtime_process_folder.create ~purpose:"account-verify" |> Unix.realpath with
  | exception (Unix.Unix_error _ | Sys_error _) ->
    Error (`Service_unavailable, "The private verification directory could not be made.")
  | private_dir ->
    Ok (Eio.Switch.run (fun sw ->
      Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_dir);
      Runtime_verification.verify_as_command ~env ~sw ~private_dir
        ~timeout_s:Runtime_verification_contract.default_timeout_s
        ~account_request:(Runtime_account_access.Own_account
          { user_id = person.user_id; provider_account_id = prepared.provider_account_id })
        prepared.runtime))

(* The status, the sentence and the code of a runtime that was not made. A
   key file that gave no key has a code, and no client started (RFC
   a-persons-api-key-is-their-own-provider-account 3.5). *)
let runtime_error_answer = function
  | Refused ((`Bad_request | `Not_found | `Service_unavailable) as status, message) ->
    status, message, None
  | Key_unusable reason ->
    let code =
      match reason with
      | Runtime_api_key_file.Key_missing ->
        Server_refusal.Code.(Key_account Key_missing)
      | Runtime_api_key_file.Key_unreadable (_ : Runtime_api_key_file.unreadable) ->
        Server_refusal.Code.(Key_account Key_unreadable)
    in
    `Conflict, key_unusable_message reason, Some code

let verify ~person ~base_path ~body request reqd =
  let answer =
    let uncoded result = Result.map_error (fun (status, message) -> status, message, None) result in
    let* provider_account_id, asked = verify_request body
      |> Result.map_error (fun message -> `Bad_request, message, None) in
    let* provider_account_id = Authz_types.Provider_account_id.of_string provider_account_id
      |> Result.map_error (fun _ -> `Not_found, unknown_account, None) in
    let* () = owned person provider_account_id |> Result.map_error runtime_error_answer in
    let* env = Option.to_result (Eio_context.get_env_opt ())
      ~none:(`Service_unavailable, "Verification requires the server process environment.", None) in
    Runtime_account_call.one_call_of provider_account_id ~busy:(`Conflict, call_running, None) (fun in_call ->
      let* prepared = person_runtime in_call person ~base_path (Asked_for asked)
        |> Result.map_error runtime_error_answer in
      let* existing = recorded_runtime person ~asked prepared |> uncoded in
      let* result = call ~env ~person prepared |> uncoded in
      log_detail result;
      let* runtime = match result.Runtime_verification.failure with
        | Some _ -> Ok `Null
        | None ->
          let* recorded =
            match existing with
            | Some recorded -> Ok recorded
            | None -> make_runtime person ~asked prepared |> uncoded in
          Ok (Verification.recorded_json ~runtime_id:(Authz_types.Runtime_id.to_string prepared.runtime_id) recorded) in
      let checked : Verification.request =
        { provider_account_id = Authz_types.Provider_account_id.to_string prepared.provider_account_id
        ; model = asked.model
        ; effort = Option.map Effort.to_string asked.effort
        ; thinking = asked.thinking
        }
      in
      Ok (Verification.answer_json checked ~verification:(Runtime_verification.to_member_json result) ~runtime)) in
  match answer with
  | Error (status, message, code) -> respond ?code ~status ~request reqd message
  | Ok json -> Http.Response.json_value ~request ~extra_headers:["cache-control", "no-store"] json reqd

module For_testing = struct
  let account_of = account_of
  let note_signed_in = note_signed_in
  let initial_account_for_login = initial_account_for_login
  let finish_login = finish
  let auth_hint_sender = auth_hint_sender
end
