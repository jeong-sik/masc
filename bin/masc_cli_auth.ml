(* See the interface. *)

module A = Authz_activation
module T = Server_startup_takeover

let ( let* ) = Result.bind
let now_ms () = int_of_float (Unix.gettimeofday () *. 1000.)

(** What a server does with an activated workspace, as a clause that follows
    "From now on" or "Once the command succeeds,": the success of {!bootstrap}
    and its help say the same sentence. *)
let account_server_line =
  "a server boots the workspace as a multi-account installation: the account server, which \
   answers the health probes (GET /health, /health/live and /health/ready), the login routes \
   of the login clients in config.json, and the pages where a person connects their own \
   subscription and runs their own Keepers. It answers no route that reads the credentials \
   of a single user"
;;

(* [held] says why nothing happens when another process holds the lease, and
   what the person who ran the command does next. *)
let with_lease ~held ~base_path f =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    Error (Printf.sprintf "the base path %s is not reachable: %s" base_path (Unix.error_message error))
  | base_path ->
    (match T.acquire_owner_lease (Host_config.host ()).base_path_lease_root base_path with
     | T.Base_path_already_owned { owner; lock_path } -> Error (held ~base_path ~lock_path owner)
     | T.Base_path_rejected rejection -> Error (T.base_path_lock_rejection_to_string rejection)
     | T.Base_path_acquired lease ->
       Fun.protect ~finally:(fun () -> T.release_base_path_lease lease) (fun () -> f base_path))
;;

(* The person opens the link from wherever they are, so its base is the public
   address the operator states, as for a Play invite. MASC_HOST and
   MASC_HTTP_PORT of this shell need not be where the server listens. The
   address is the one a server started on this base path reads:
   transport.http_base_url of the runtime.toml of the base path. The settings
   are loaded as the server loads them, so settings the server would refuse
   refuse the link too. *)
let public_base_url ~base_path =
  let setting = Env_config_core.http_base_url_setting in
  let* (_ : int) =
    Result.map_error
      (fun failure ->
         "the settings a server on this base path reads do not load (its environment \
          and its runtime.toml), so it would not start either: "
         ^ Keeper_runtime_config.load_failure_to_string failure)
      (Keeper_runtime_config.load_and_apply ~base_path)
  in
  match Env_config_core.masc_http_base_url_opt () with
  | None ->
    Error
      ("no base URL is set ("
       ^ setting
       ^ "), so the link has no address; set one to the http(s) address the person opens")
  | Some base ->
    if Masc.Play_invite.is_http_public_base_url base
    then Ok base
    else
      (* The value is not echoed: a refused URL can carry a password. *)
      Error
        ("the base URL ("
         ^ setting
         ^ ") is not an http(s) origin with no user, path, query or fragment, so it \
            cannot carry the link")
;;

(** A running account server issues invitations itself, so the person is sent
   there before the shared guidance on the lease. Only a workspace whose
   config.json asks for multi-account use boots that server; the holder of any
   other lease serves neither the account workspace nor the route, and only the
   shared guidance is given. The lease does not identify its holder
   ({!T.base_path_owner}), so the sentence says what holds when the holder is
   the account server, and the shared guidance keeps the lock file and the
   warning about the recorded PID. The account workspace is named by the address
   the link would carry; when that is missing or refused, the reason is given, since
   this command needs it as well. *)
let invite_held ~base_path ~lock_path owner =
  let shared = T.base_path_contention_message ~base_path ~lock_path owner in
  match Authz_boot_mode_read.check_config ~base_path with
  | Error (_ : Authz_boot_mode.refusal) -> shared
  | Ok () ->
    let account, address_note =
      match public_base_url ~base_path with
      | Ok base -> base ^ Dashboard_link.(path Account), ""
      | Error reason ->
        ( Dashboard_link.(path Account)
        , " It also needs an address for the link: " ^ reason ^ "." )
    in
    Printf.sprintf
      "the lease of the workspace is held, so nothing is written. When its holder is \
       the account server of this workspace, an Admin who has signed in issues \
       invitations from it with no stop of the server: Account → Invites of the \
       dashboard, opened from %s, or POST %s \
       (docs/guides/account-server-invitations.md). This command writes one only \
       while the lease is free.%s %s"
      account
      Login_invite_routes.path
      address_note
      shared
;;

(* The address is read before anything is written, so a link that could not
   be printed writes nothing. *)
let under_lease ~held ~base_path write =
  with_lease ~held ~base_path (fun base_path ->
    let* base_url = public_base_url ~base_path in
    let* written =
      Eio_main.run (fun _env ->
        write
          ~base_path
          ~config_dir:(Env_config_core.masc_config_dir_opt ())
          ~now_ms)
    in
    Ok (base_url, written))
;;

(* The invitation is committed by now. A link that did not reach the output is
   reported, so the exit code does not claim it was printed. The link is
   flushed before the next steps, so a failure after it is not taken for a
   lost link: the exit code says whether the link was printed, and a lost step
   is reported on its own. *)
let print_link ~command ~base_url ~next invitation =
  Printf.printf
    "\nThe link works once, until %s, and is not shown again:\n  %s\n"
    (Time_codec.rfc3339_of_unix (float_of_int (A.expires_at_ms invitation) /. 1000.))
    (A.link ~base_url invitation);
  match flush stdout with
  | exception Sys_error detail ->
    Printf.eprintf
      "masc auth %s: the invitation is written, and its link did not reach the standard \
       output: %s; masc auth invite writes another\n"
      command
      detail;
    1
  | () ->
    Printf.printf
      "\nNext:\n%s"
      (String.concat
         ""
         (List.mapi (fun index step -> Printf.sprintf "  %d. %s\n" (index + 1) step) next));
    (match flush stdout with
     | () -> 0
     | exception Sys_error detail ->
       Printf.eprintf
         "masc auth %s: the link is printed, and the next steps did not reach the \
          standard output: %s\n"
         command
         detail;
       0)
;;

(* Both commands leave the workspace with no server on it. A trial on this
   machine runs the preview in place of the server (account-server-setup.md). *)
let start_step ~base_url ~base_path =
  Printf.sprintf
    "Start the account server where %s reaches it: masc start --base-path %s --port \
     <port>, with the client secret of each login client of config.json exported. \
     The server reads its address as this command did (%s) \
     (docs/guides/account-server-setup.md, step 3). A trial on this machine runs masc \
     auth preview in its place (the same guide, \"Try it on this machine first\")."
    base_url
    (Filename.quote base_path)
    Env_config_core.http_base_url_setting
;;

let refused command reason =
  Printf.eprintf "masc auth %s: %s\n" command reason;
  1
;;

(* What people may connect is read from runtime.toml
   ([Server_runtime_setup_actions.config]): the file the address came from, so
   a base path without it was refused before anything was written. The
   command writes no runtime.toml. *)
let connections_line ~config_path =
  Printf.sprintf
    "- The account server reads what people may connect from %s at each request \
     (docs/guides/account-server-setup.md, step 6).\n"
    config_path
;;

(** [masc auth bootstrap]: activates a multi-account installation on a base
    path where no server runs (design 5.1-1, 8.4, plan B3d-1).

    The command takes the BasePath lease, so a running server, another
    activation, or a server that starts meanwhile waits on the lease or is
    refused. Before anything is written it reads the public address that the
    person opens, as a server started on the base path reads it:
    [transport.http_base_url] of the runtime.toml of the base path, which it
    loads as the server does (settings
    that do not load refuse the command). It refuses when the address is not an
    http(s) origin with no path; [MASC_HOST] and [MASC_HTTP_PORT] are not read,
    because the server can listen elsewhere. It then runs the two steps of
    {!Authz_activation} and prints
    {!Authz_activation.link} once on standard output. The link is printed
    nowhere else.

    The command writes no runtime.toml. The account server reads what people
    may connect from the file the address came from
    ({!Server_runtime_setup_actions.config_path}).

    Returns the exit code: [0] once the link is printed, [1] otherwise, with
    the reason on standard error. *)
let bootstrap ~base_path ~external_store =
  let activate ~base_path ~config_dir ~now_ms =
    let* prepared =
      Result.map_error
        A.error_to_string
        (A.prepare ~base_path ~config_dir ~external_store ~now_ms)
    in
    Result.map
      (fun activated ->
         activated, Masc.Server_runtime_setup_actions.config_path ~base_path)
      (Result.map_error A.error_to_string (A.complete prepared))
  in
  match under_lease ~held:T.base_path_contention_message ~base_path activate with
  | Error reason -> refused "bootstrap" reason
  | Ok (base_url, ({ A.workspace_id; invitation }, config_path)) ->
    Printf.printf
      "Multi-account use is on for workspace %s.\n\
       - From now on %s.\n\
       - The external store is %s.\n\
       %s\
       The first Admin is invited.\n"
      (Authz_types.Workspace_id.to_string workspace_id)
      account_server_line
      external_store
      (connections_line ~config_path);
    print_link
      ~command:"bootstrap"
      ~base_url
      ~next:
        [ start_step ~base_url ~base_path
        ; "Hand the link to the person who becomes the first Admin. They open it and \
           sign in."
        ]
      invitation
;;

(** [masc auth invite]: writes one more Admin invitation with
    {!Authz_activation.invite}, under the lease and with the reads of
    {!bootstrap} first, and prints its link once. For a first invitation that
    expired before it was spent, or whose link was lost. Same exit codes. *)
let invite ~base_path =
  let invite ~base_path ~config_dir ~now_ms =
    Result.map_error
      A.invite_error_to_string
      (A.invite ~base_path ~config_dir ~now_ms)
  in
  match under_lease ~held:invite_held ~base_path invite with
  | Error reason -> refused "invite" reason
  | Ok (base_url, invitation) ->
    (* No flush here: [print_link] flushes this line with the link. *)
    print_string
      "One more Admin is invited. Earlier invitations stay open until they are spent or \
       expire.\n";
    print_link
      ~command:"invite"
      ~base_url
      ~next:
        [ start_step ~base_url ~base_path
        ; "Hand the link to the person. They open it and sign in."
        ; Printf.sprintf
            "Once an Admin has signed in, Member and Admin invitations come from \
             Account → Invites of the dashboard, opened from %s, with no stop of the \
             server."
            (base_url ^ Dashboard_link.(path Account))
        ]
      invitation
;;

(* ---- masc auth service-credential (plan C4-9) ---- *)

module H = Authz_service_credential_host

(* The calls open the writer zone under the lease of the base path, as an
   invitation does. *)
let under_lease_only ~base_path call =
  with_lease ~held:T.base_path_contention_message ~base_path (fun base_path ->
    Eio_main.run (fun _env ->
      Result.map_error
        H.error_to_string
        (call
           ~base_path
           ~config_dir:(Env_config_core.masc_config_dir_opt ())
           ~now_ms)))
;;

(** [masc auth service-credential issue] (plan C4-9): issues a Service
    credential for [service] while no server runs on the workspace, and prints
    its token once. *)
let service_credential_issue ~base_path ~service =
  match
    under_lease_only ~base_path (fun ~base_path ~config_dir ~now_ms ->
      H.issue ~base_path ~config_dir ~now_ms ~service)
  with
  | Error reason -> refused "service-credential issue" reason
  | Ok token ->
    let id =
      Authz_types.Service_credential_id.to_string
        (Authz_credential_token.Service_credential.id token)
    in
    (* The credential is committed by now. When the token does not reach the
       output, the standard error names the credential, so the operator
       revokes this one and no other; the token is not printed again. A reader
       that went away gives EPIPE here instead of killing the process. SIGPIPE
       stays ignored until the process ends, so the flush at exit of the
       unwritten token fails quietly and the exit code stays 1. *)
    Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
    (match
       Printf.printf
         "The service %s has a new credential, %s. Its token is not shown again:\n%s\n"
         service
         id
         (Authz_credential_token.Service_credential.to_string token);
       flush stdout
     with
     | () -> 0
     | exception Sys_error detail ->
       Printf.eprintf
         "masc auth service-credential issue: the credential %s is written, and its \
          token did not reach the standard output: %s; revoke it with masc auth \
          service-credential revoke --credential %s and issue another\n%!"
         id
         detail
         id;
       1)
;;

(* [masc auth service-credential revoke]: ends the credential [credential]. *)
let service_credential_revoke ~base_path ~credential =
  match
    under_lease_only ~base_path (fun ~base_path ~config_dir ~now_ms ->
      H.revoke ~base_path ~config_dir ~now_ms ~credential)
  with
  | Error reason -> refused "service-credential revoke" reason
  | Ok () ->
    Printf.printf "The credential %s is revoked.\n" credential;
    0
;;

let status_label = function
  | Authz_service_credential_state.Open -> "open"
  | Authz_service_credential_state.Revoked -> "revoked"
;;

(** [masc auth service-credential list]: every credential with its service,
    the time it was issued and whether it is open. No secret is printed. *)
let service_credential_list ~base_path =
  match under_lease_only ~base_path H.list with
  | Error reason -> refused "service-credential list" reason
  | Ok [] ->
    print_endline "No Service credential is issued.";
    0
  | Ok listed ->
    List.iter
      (fun { H.credential_id; service_id; issued_at_ms; status } ->
        Printf.printf
          "%s\t%s\t%s\t%s\n"
          (Authz_types.Service_credential_id.to_string credential_id)
          (Authz_types.Service_id.to_string service_id)
          (Time_codec.rfc3339_of_unix (float_of_int issued_at_ms /. 1000.))
          (status_label status))
      listed;
    0
;;

(** [masc auth preflight-operator-keepers]: lists and validates the existing
    Keeper definitions under the workspace lease, without registering them. *)
let preflight_operator_keepers ~base_path =
  match
    with_lease ~held:T.base_path_contention_message ~base_path (fun base_path ->
      Result.map_error
        Server_accounts.keeper_migration_refusal_to_string
        (Server_accounts.preflight_operator_keepers ~base_path))
  with
  | Error reason -> refused "preflight-operator-keepers" reason
  | Ok names ->
    Printf.printf "Keeper definitions checked: %d\n" (List.length names);
    List.iter (fun name -> print_endline (Authz_types.Engine_name.to_string name)) names;
    0
;;

(** [masc auth register-operator-keepers]: records ownership of the selected
    existing Keeper definitions under the workspace lease. *)
let register_operator_keepers ~base_path ~names =
  let parse_name name =
    Result.map_error
      (fun error -> Printf.sprintf "%S: %s" name (Authz_id.error_to_string error))
      (Authz_types.Engine_name.of_string name)
  in
  let rec parse names = function
    | [] -> Ok (List.rev names)
    | name :: rest ->
      let* engine_name = parse_name name in
      parse (engine_name :: names) rest
  in
  let register base_path =
    let* names = parse [] names in
    Eio_main.run (fun _env ->
      let* store_path =
        Result.map_error
          A.invite_error_to_string
          (A.active_store ~base_path ~config_dir:(Env_config_core.masc_config_dir_opt ()))
      in
      let* zone =
        Result.map_error
          Authz_zone.open_error_to_string
          (Authz_zone.open_at_start ~changes:None
             ~now_ms
             ~log_path:(Authz_log.path_of_base_path ~base_path)
             ~store_path)
      in
      Result.map_error
        Server_accounts.operator_registration_error_to_string
        (Server_accounts.register_operator_keepers ~base_path ~zone names))
  in
  match with_lease ~held:T.base_path_contention_message ~base_path register with
  | Error reason -> refused "register-operator-keepers" reason
  | Ok registrations ->
    List.iter
      (fun registration ->
         let status, name =
           match registration with
           | Server_accounts.Registered name -> "registered", name
           | Server_accounts.Already_registered name -> "already registered", name
         in
         Printf.printf "%s: %s\n" (Authz_types.Engine_name.to_string name) status)
      registrations;
    0
;;

(* ---- masc auth preview (plan, preview scope P3) ---- *)

(** The environment variable that holds the client secret of the GitHub OAuth
    App of {!preview}: [MASC_GITHUB_CLIENT_SECRET]. *)
let github_client_secret_env = "MASC_GITHUB_CLIENT_SECRET"
(* 8940, a port the server does not take: [masc serve] listens on 8935. *)
let default_preview_port = 8940
let preview_host = "127.0.0.1"
let preview_backlog = 16

(* The listener admits only the authority it binds, as the server does
   before it routes (Server_request_authority). *)
let preview_handler ~trust_policy router (_ : Eio.Net.Sockaddr.stream) gluten_reqd =
  let reqd = gluten_reqd.Gluten.Reqd.reqd in
  let neutral_reqd = Masc.Http_reqd.of_gluten gluten_reqd in
  let request = Httpun.Reqd.request reqd in
  match Server_request_authority.classify_http1_request ~trust_policy request with
  | Server_request_authority.Single authority ->
    Server_request_authority.with_current authority (fun () ->
      Masc.Http_server_eio.Router.dispatch router request neutral_reqd)
  | Server_request_authority.Missing
  | Server_request_authority.Multiple
  | Server_request_authority.Malformed
  | Server_request_authority.Untrusted ->
    Masc.Http_server_eio.Response.text
      ~status:`Bad_request
      (Printf.sprintf "the Host of the request is not %s" preview_host)
      neutral_reqd
;;

let serve_preview ~base_path ~store ~port github =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Crypto_rng.ensure_default ();
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      let clock = Eio.Stdenv.clock env in
      let log_path = Authz_log.path_of_base_path ~base_path in
      let* zone =
        Result.map_error
          (fun error -> "the authorization zone is not opened: " ^ Authz_zone.open_error_to_string error)
          (Authz_zone.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store)
      in
      (* A login check and a verification start an official client only on a
         home of the person who asked (plan D2-4). *)
      let* (_ : Runtime_account_access.published) =
        Result.map_error
          Runtime_account_access.publish_error_to_string
          (Runtime_account_access.publish
             (Runtime_account_access.Multi_account
                { zone; base_path; now = (fun () -> Eio.Time.now clock) }))
      in
      let* trust_policy =
        Result.map_error
          Server_request_authority.trust_policy_error_to_string
          (Server_request_authority.make_trust_policy
             ~bind_host:preview_host
             ~bind_port:port ~https_port:None
             ~explicit_base_url:None)
      in
      let routes =
        Server_account_login.routes
          ~clock
          ~zone
          { Server_account_login.google = None; github = Some github; slack = None }
      in
      let router =
        Server_accounts.add_routes_of_people
          routes
          ~slack:None
          ~sw
          ~env
          ~base_path
          ~observer_cursor:(fun _ ~now_ms:_ ~request_authority:_ _ -> None)
          (Masc.Http_server_eio.Router.create ())
      in
      let address = `Tcp (Eio.Net.Ipaddr.V4.loopback, port) in
      match
        Server_bootstrap_http.listen_tcp_result
          ~sw
          ~net:(Eio.Stdenv.net env)
          ~backlog:preview_backlog
          address
      with
      | Error reason ->
        Error (Printf.sprintf "%s:%d is not listened on: %s" preview_host port reason)
      | Ok socket ->
        let base_url = Printf.sprintf "http://%s:%d" preview_host port in
        Printf.printf
          "The multi-account preview listens on %s. Open %s/ in a browser, or the link of \
           masc auth invite made with transport.http_base_url = \"%s\" in runtime.toml. It serves the login routes \
           and the unified dashboard of a signed-in person at %s, where the person connects their own \
           subscription and runs their Keepers on it. Stop it with Ctrl-C.\n%!"
          base_url
          base_url
          base_url
          Dashboard_link.root;
        (* As the account server does at its start: the page that stands in
           for the dashboard names no reason to the browser. *)
        (match Server_account_console.unreadable () with
         | None -> ()
         | Some reason ->
           Printf.printf
             "%s answers 503 in this preview: %s.\n%!"
             Dashboard_link.root
             reason);
        (* And which providers offer people no model to check. The access
           is published above. *)
        List.iter
          (fun line -> Printf.printf "%s.\n%!" line)
          (Masc.Server_person_integrations.start_lines ~base_path);
        (* What a stopped preview left ends beside the routes, as at the
           start of the account server. The access is published above. *)
        Server_stopped_work.start ~sw ~env ~zone ~base_path;
        Server_bootstrap_http.serve
          ~sw
          ~clock
          ~socket
          ~addr_label:(Printf.sprintf "%s:%d" preview_host port)
          ~request_handler:(preview_handler ~trust_policy router);
        Ok ()))
;;

(** [masc auth preview]: serves the localhost preview of multi-account login
    on [http://127.0.0.1:<port>] until the process ends (plan, preview scope
    P3).

    It goes on only where {!invite} would: a boot finds [Multi_account] with
    an external store that matches the log. It holds the BasePath lease while
    it runs, so no server runs on the base path meanwhile. It serves the
    routes of {!Server_accounts.add_routes_of_people}, as the account server
    does: the login routes, the routes of a person, the MCP endpoint of a
    person among them, and the console. It serves no Board route. Once it
    holds the lease it calls [select_dashboard], which picks the dashboard
    bundle the console is read from as [masc start] does. The GitHub client
    is {!Login_client.loopback} with [github_client_id] and the secret of
    {!github_client_secret_env}, whose value is printed nowhere.

    Returns [1] with the reason on standard error when it cannot start, and
    [0] when the listener stops. *)
let preview ~select_dashboard ~base_path ~port ~github_client_id =
  let github =
    match Sys.getenv_opt github_client_secret_env with
    | None -> Error (github_client_secret_env ^ " is not set")
    | Some client_secret ->
      Result.map_error
        Login_client.loopback_error_to_string
        (Login_client.loopback
           ~client_id:github_client_id
           ~client_secret
           ~port
           ~path:Server_login_http.github_callback_path)
  in
  let run =
    let* github = github in
    with_lease ~held:T.base_path_contention_message ~base_path (fun base_path ->
      let* store =
        Result.map_error
          A.invite_error_to_string
          (A.active_store
             ~base_path
             ~config_dir:(Env_config_core.masc_config_dir_opt ()))
      in
      (* As masc start does once it holds the lease: the account server serves
         the dashboard bundle this selects. *)
      select_dashboard ();
      serve_preview ~base_path ~store ~port github)
  in
  match run with
  | Ok () -> 0
  | Error reason -> refused "preview" reason
;;

open Cmdliner

let cmd =
  let external_store =
    let doc =
      "Absolute path of the external store of the authorization log. Put it \
       outside what the backups of the base path copy: a backup restored over \
       the base path must not take the store back with it."
    in
    Arg.(required & opt (some string) None & info [ "external-store" ] ~docv:"PATH" ~doc)
  in
  let bootstrap_cmd =
    let doc =
      "Activate multi-account use while no server runs on the workspace, and \
       print the link of the first Admin invitation once."
    in
    let man =
      [ `S Manpage.s_description
      ; `P
          "config.json must decode (it holds only the login clients), and \
           the workspace must hold no authorization log and no external \
           store yet. The command takes the workspace lease, so stop the \
           server first."
      ; `P
          "The base URL must be the http(s) address the person opens; the link \
           is built on it. It is transport.http_base_url of the runtime.toml \
           of the base path, which the server reads the same way."
      ; `P
          "The link carries the invitation token after #, so a browser keeps \
           it out of the request URL. Only a digest of the token is written. \
           The invitation works once and expires after 24 hours."
      ; `P
          "A workspace with no .masc/config/runtime.toml gets the one this \
           release ships, once the checks of the activation pass and before \
           anything is activated: the account server reads what people may \
           connect from it. An entry that is there is kept. The command \
           activates nothing when it cannot put the file there."
      ; `P
          ("Once the command succeeds, "
           ^ account_server_line
           ^ ".")
      ]
    in
    Cmd.v
      (Cmd.info "bootstrap" ~doc ~man)
      Term.(
        const (fun base_path external_store ->
          bootstrap
            ~base_path
            ~external_store)
        $ Masc_cli_workspace.base_path
        $ external_store)
  in
  let invite_cmd =
    let doc =
      "Write one more Admin invitation while no server runs on the workspace, \
       and print its link once."
    in
    let man =
      [ `S Manpage.s_description
      ; `P
          "For a first invitation that expired before it was spent, or whose \
           link was lost. The workspace must be activated with masc auth \
           bootstrap. It adds one Admin invitation each time and revokes none: \
           an earlier link stays usable until it is spent or expires, even when \
           it was lost. This build has no command that revokes an invitation or \
           writes a Member invitation."
      ; `P
          "The base URL must be the http(s) address the person opens, read as \
           for masc auth bootstrap. The command takes the workspace lease, so \
           stop the server first."
      ; `P
          "While the account server runs, an Admin who has signed in issues \
           Member and Admin invitations from Account → Invites of the \
           dashboard (/dashboard#/account/invites), with no stop of the server. \
           When the lease is held, the refusal of this command points there."
      ]
    in
    Cmd.v
      (Cmd.info "invite" ~doc ~man)
      Term.(
        const (fun base_path ->
          invite ~base_path)
        $ Masc_cli_workspace.base_path)
  in
  let preflight_operator_keepers_cmd =
    let doc =
      "Validate existing Keeper definitions before a multi-account migration. Stop the server first."
    in
    Cmd.v
      (Cmd.info "preflight-operator-keepers" ~doc)
      Term.(
        const (fun base_path ->
          preflight_operator_keepers
            ~base_path)
        $ Masc_cli_workspace.base_path)
  in
  let register_operator_keepers_cmd =
    let names =
      let doc = "Engine name of an existing Keeper definition. Repeat for each Keeper." in
      Arg.(non_empty & opt_all string [] & info [ "keeper" ] ~docv:"NAME" ~doc)
    in
    let doc = "Register selected, existing operator Keepers in an active account workspace." in
    let man =
      [ `S Manpage.s_description
      ; `P "Stop the server first. This command only writes ownership records; it does not enable operator turn execution."
      ; `P
          "Each registration reserves its engine name permanently. Once written, an operator Keeper record cannot be read by a binary that predates operator Keeper ownership."
      ]
    in
    Cmd.v
      (Cmd.info "register-operator-keepers" ~doc ~man)
      Term.(
        const (fun base_path names ->
          register_operator_keepers
            ~base_path
            ~names)
        $ Masc_cli_workspace.base_path
        $ names)
  in
  let preview_cmd =
    let doc =
      "Serve a localhost preview of multi-account login on 127.0.0.1, while no \
       server runs on the workspace."
    in
    let man =
      [ `S Manpage.s_description
      ; `P
          "A person signs in with GitHub, connects their own Claude Code or \
           Codex subscription, makes Runtimes and Keepers on it, and sends a \
           Keeper a message that the subscription answers once. The preview \
           serves the login routes, the dashboard of a signed-in person at \
           /dashboard, the routes of a person's own subscriptions, \
           Runtimes and Keepers, and the MCP endpoint of a person, and no \
           Board route. It takes the workspace lease until it stops."
      ; `P
          "The workspace must be activated with masc auth bootstrap. Make the \
           invitation link with transport.http_base_url = \"http://127.0.0.1:PORT\" \
           in runtime.toml so it opens the preview."
      ; `P
          ("The GitHub OAuth App needs the callback URL \
            http://127.0.0.1/auth/github/callback; GitHub takes a loopback \
            redirect on any port. Its client secret is read from "
           ^ github_client_secret_env
           ^ ".")
      ]
    in
    let port =
      let doc = "The port on 127.0.0.1." in
      Arg.(value & opt int default_preview_port & info [ "port" ] ~docv:"PORT" ~doc)
    in
    let github_client_id =
      let doc = "The client ID of the GitHub OAuth App." in
      Arg.(required & opt (some string) None & info [ "github-client-id" ] ~docv:"ID" ~doc)
    in
    Cmd.v
      (Cmd.info "preview" ~doc ~man)
      Term.(
        const (fun base_path port github_client_id ->
          preview
            ~select_dashboard:Masc_server_process.initialize_served_identity
            ~base_path
            ~port
            ~github_client_id)
        $ Masc_cli_workspace.base_path
        $ port
        $ github_client_id)
  in
  let doc = "Set up multi-account authorization on this workspace." in
  let service_credential_cmd =
    let lease_note =
      `P
        "The workspace must be activated with masc auth bootstrap. The command \
         takes the workspace lease, so stop the server first."
    in
    let issue_cmd =
      let service =
        let doc = "The id of the service the credential acts as." in
        Arg.(required & opt (some string) None & info [ "service" ] ~docv:"SERVICE" ~doc)
      in
      let doc = "Issue a Service credential and print its token once." in
      Cmd.v
        (Cmd.info "issue" ~doc ~man:[ `S Manpage.s_description; lease_note ])
        Term.(
          const (fun base_path service ->
            service_credential_issue ~base_path ~service)
          $ Masc_cli_workspace.base_path
          $ service)
    in
    let revoke_cmd =
      let credential =
        let doc = "The id of the credential, as masc auth service-credential list prints it." in
        Arg.(required & opt (some string) None & info [ "credential" ] ~docv:"ID" ~doc)
      in
      let doc = "Revoke a Service credential." in
      Cmd.v
        (Cmd.info "revoke" ~doc ~man:[ `S Manpage.s_description; lease_note ])
        Term.(
          const (fun base_path credential ->
            service_credential_revoke ~base_path ~credential)
          $ Masc_cli_workspace.base_path
          $ credential)
    in
    let list_cmd =
      let doc = "List the Service credentials with their service and status, with no secret." in
      Cmd.v
        (Cmd.info "list" ~doc ~man:[ `S Manpage.s_description; lease_note ])
        Term.(
          const (fun base_path ->
            service_credential_list ~base_path)
          $ Masc_cli_workspace.base_path)
    in
    let doc = "Issue, revoke and list the credentials of internal services (plan C4-9)." in
    Cmd.group (Cmd.info "service-credential" ~doc) [ issue_cmd; revoke_cmd; list_cmd ]
  in
  Cmd.group
    (Cmd.info "auth" ~doc)
    [ bootstrap_cmd
    ; invite_cmd
    ; preview_cmd
    ; service_credential_cmd
    ; preflight_operator_keepers_cmd
    ; register_operator_keepers_cmd
    ]
