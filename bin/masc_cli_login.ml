(* See the interface. *)

module Upgrade = Server_upgrade_preparation
module Takeover = Server_startup_takeover

open Result.Syntax
let now_ms () = int_of_float (Unix.gettimeofday () *. 1000.)
let whoami_path = "/api/v1/auth/whoami"

let resolve_workspace_base_path base_path =
  let normalized = Env_config.normalize_masc_base_path_input base_path in
  (try Fs_compat.mkdir_p normalized with
   | Sys_error _ | Unix.Unix_error _ -> ());
  match Unix.realpath normalized with
  | resolved -> Ok resolved
  | exception Unix.Unix_error (error, _, _) ->
    Error
      (Printf.sprintf
         "the workspace path %s is not reachable: %s"
         normalized
         (Unix.error_message error))
;;

let with_lease ~base_path f =
  match Takeover.acquire_owner_lease (Host_config.host ()).base_path_lease_root base_path with
  | Takeover.Base_path_already_owned { owner; lock_path } ->
    Error (Takeover.base_path_contention_message ~base_path ~lock_path owner)
  | Takeover.Base_path_rejected rejection ->
    Error (Takeover.base_path_lock_rejection_to_string rejection)
  | Takeover.Base_path_acquired lease ->
    Fun.protect ~finally:(fun () -> Takeover.release_base_path_lease lease) (fun () -> f ())
;;

let check_ready ~clock ~origin ~base_path ~port listener =
  match
    Masc_http_client.get_sync
      ~clock
      ~timeout_sec:Masc_http_client.default_request_timeout_sec
      ~url:(origin ^ Server_health_paths.readiness)
      ~headers:[]
      ()
  with
  | Ok (200, (_ : string)) -> Ok ()
  | Ok ((_ : int), (_ : string)) ->
    Error "The workspace server is still starting. Retry once it is ready."
  | Error (_ : string) ->
    Error
      (Printf.sprintf
         "The server of %s (pid %d) announces port %d and does not answer there. Retry when it is running."
         base_path
         (Upgrade.listener_pid listener)
         port)
;;

let confirm_listener listener =
  Upgrade.confirm listener |> Result.map_error (Upgrade.departure_sentence listener)
;;

let ensure_bootstrapped_multi_account ~base_path ~config_dir =
  match Authz_boot_mode_read.boot ~base_path ~config_dir with
  | Error (first, rest) -> Error (String.concat "; " (first :: rest))
  | Ok (Authz_boot_mode_read.Multi_account booted) ->
    let* () = Authz_activation.resume_initial_operator ~booted ~now_ms in
    Ok (`Existing booted)
  | Ok (Authz_boot_mode_read.Needs_auto_bootstrap { base_path = bp; login_clients = _ }) ->
    let* operator_keepers =
      Result.map_error
        Server_accounts.keeper_migration_refusal_to_string
        (Server_accounts.preflight_operator_keepers ~base_path:bp)
    in
    let* (_ : Authz_activation.auto_bootstrapped) =
      Result.map_error
        Authz_activation.auto_bootstrap_error_to_string
        (Authz_activation.auto_bootstrap
           ~base_path:bp
           ~config_dir
           ~external_store:None
           ~operator_keepers
           ~now_ms)
    in
    (match Authz_boot_mode_read.boot ~base_path:bp ~config_dir with
     | Ok (Authz_boot_mode_read.Multi_account booted) -> Ok (`Bootstrapped booted)
     | Ok (Authz_boot_mode_read.Needs_auto_bootstrap _) ->
       Error "auto-bootstrap completed but workspace still reads as unbootstrapped"
     | Error (first, rest) -> Error (String.concat "; " (first :: rest)))
;;

let verify_running_login ~clock ~base_path ~port listener =
  let origin = Host_address.loopback_origin ~port:(Upgrade.listener_port listener) in
  let* () = check_ready ~clock ~origin ~base_path ~port listener in
  let* () = confirm_listener listener in
  match Authz_local_operator.read_key ~base_path with
  | Ok (_ : string) ->
    let* (_ : Authz_browser_session.Cookie.t) =
      Masc_cli_owner_upgrade.refresh_local_operator_session ~clock ~origin ~base_path
    in
    Ok "verified"
  | Error Authz_local_operator.Key_absent ->
    let* cookie =
      Authz_local_operator.read_session ~base_path
      |> Result.map_error Authz_local_operator.session_read_error_to_string
    in
    let* () = confirm_listener listener in
    let headers =
      [ "cookie", Authz_browser_request.session_cookie ^ "=" ^ Authz_browser_session.Cookie.to_value cookie
      ; "origin", origin
      ]
    in
    (match
       Masc_http_client.get_sync
         ~clock
         ~timeout_sec:Masc_http_client.default_request_timeout_sec
         ~url:(origin ^ whoami_path)
         ~headers
         ()
     with
     | Ok (200, (_ : string)) -> Ok "verified"
     | Ok (status, (_ : string)) ->
       Error
         (Printf.sprintf
            "local-operator session verification failed (HTTP %d); sign in through the dashboard at %s%s"
            status
            origin
            Dashboard_link.(path Account))
     | Error detail -> Error ("local-operator session verification did not answer: " ^ detail))
  | Error ((Authz_local_operator.Key_unreadable _ | Authz_local_operator.Key_mismatch) as err) ->
    Error (Authz_local_operator.verify_error_to_string err)
;;

let login_offline ~base_path =
  with_lease ~base_path (fun () ->
    let config_dir = Env_config_core.masc_config_dir_opt () in
    Eio_main.run (fun _env ->
      Crypto_rng.ensure_default ();
      let* ensured = ensure_bootstrapped_multi_account ~base_path ~config_dir in
      match ensured with
      | `Bootstrapped (_ : Authz_boot_mode_read.multi_account) -> Ok "bootstrapped"
      | `Existing (_ : Authz_boot_mode_read.multi_account) ->
        (match Authz_local_operator.read_session ~base_path with
         | Ok (_ : Authz_browser_session.Cookie.t) -> Ok "stored"
         | Error Authz_local_operator.Session_absent
           when Authz_local_operator.has_key ~base_path ->
           Ok "key_ready_for_start"
         | Error
             (( Authz_local_operator.Session_absent
              | Authz_local_operator.Session_unreadable _
              | Authz_local_operator.Session_malformed ) as err) ->
           Error
             (Authz_local_operator.session_read_error_to_string err
              ^ "; start the server with `masc start` or sign in through the dashboard"))))
;;

let login_urls ~port =
  let base_origin = Host_address.loopback_origin ~port in
  base_origin ^ "/", base_origin ^ Dashboard_link.(path Account), base_origin ^ "/mcp"
;;

(** [login ~base_path ~port ~as_json] ensures a Multi-Account local-operator
    credential is ready for [base_path] and prints clean text or JSON without
    leaking any secret bytes. Returns process exit code [0] on success, [1] on
    refusal. *)
let login ~base_path ~port ~as_json =
  let result =
    let* base_path = resolve_workspace_base_path base_path in
    let root = (Host_config.host ()).base_path_lease_root in
    let* owner =
      Upgrade.owner_without_making root ~base_path ~port
      |> Result.map_error Takeover.owner_capture_error_to_string
    in
    let* session_status =
      match owner with
      | Upgrade.Server_here listener ->
        Masc_cli_owner_upgrade.with_http (fun _sw clock ->
          verify_running_login ~clock ~base_path ~port listener)
      | Upgrade.Unowned -> login_offline ~base_path
      | (Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _) as other ->
        let lease_dir = Upgrade.lease_directory root ~base_path in
        Error (Upgrade.owner_sentence ~lease_dir ~base_path ~port other)
    in
    Ok (base_path, session_status)
  in
  match result with
  | Error message ->
    Printf.eprintf "login failed: %s\n%!" message;
    1
  | Ok (base_path, session_status) ->
    let dashboard_url, accounts_url, mcp_url = login_urls ~port in
    let session_file = Authz_local_operator.session_path ~base_path in
    if as_json
    then
      print_endline
        (Yojson.Safe.pretty_to_string
           (`Assoc
               [ "status", `String "ok"
               ; "auth_mode", `String "multi_account"
               ; "base_path", `String base_path
               ; "session_status", `String session_status
               ; "session_file", `String session_file
               ; "dashboard_url", `String dashboard_url
               ; "accounts_url", `String accounts_url
               ; "mcp_url", `String mcp_url
               ]))
    else
      print_endline
        (String.concat
           "\n"
           [ "MASC Login (Multi-Account RBAC)"
           ; "status: ok"
           ; Printf.sprintf "base_path: %s" base_path
           ; Printf.sprintf "session_status: %s" session_status
           ; Printf.sprintf "session_file: %s" session_file
           ; Printf.sprintf "dashboard_url: %s" dashboard_url
           ; Printf.sprintf "accounts_url: %s" accounts_url
           ; Printf.sprintf "mcp_url: %s" mcp_url
           ; ""
           ; "For external MCP clients, run `masc mcp-config --client env|codex|claude-desktop` to issue a scoped PAT."
           ]);
    0
;;

let is_valid_env_var name =
  let len = String.length name in
  len > 0
  &&
  match name.[0] with
  | 'A' .. 'Z' | 'a' .. 'z' | '_' ->
    let rec loop i =
      if i >= len
      then true
      else (
        match name.[i] with
        | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> loop (i + 1)
        | _ -> false)
    in
    loop 1
  | _ -> false
;;

let resolve_pat_expiry_ms ~expiring ~expiry_hours =
  let hour_ms = 3600 * 1000 in
  match expiring, expiry_hours with
  | true, Some _ -> Error "--expiring and --expiry-hours name different lifetimes; pass one"
  | true, None -> Ok (Some (now_ms () + (24 * hour_ms)))
  | false, Some hours when hours < 1 || hours > 8760 ->
    Error "--expiry-hours must be between 1 and 8760"
  | false, Some hours -> Ok (Some (now_ms () + (hours * hour_ms)))
  | false, None -> Ok None
;;

let parse_issued_pat_response ~status body =
  if status <> 200
  then (
    let detail =
      match Masc.Refusal_sentence.of_body body with
      | Some sentence -> ": " ^ sentence
      | None -> ""
    in
    Error (Printf.sprintf "the server refused PAT issuance (HTTP %d)%s" status detail))
  else (
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error detail ->
      Error ("the server returned non-JSON from PAT issuance: " ^ detail)
    | json ->
      (match Yojson.Safe.Util.member "token" json with
       | `String raw ->
         (match Authz_credential_token.read (String.trim raw) with
          | Authz_credential_token.Pat_token pat -> Ok pat
          | Authz_credential_token.Service_credential_token _
          | Authz_credential_token.Player_credential_token _
          | Authz_credential_token.Pat_malformed
          | Authz_credential_token.Service_credential_malformed
          | Authz_credential_token.Player_credential_malformed
          | Authz_credential_token.No_prefix ->
            Error "the server returned an unreadable PAT token")
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
         Error "the server PAT response omitted token"))
;;

let issue_pat_online ~clock ~base_path ~port ~name ~expires_at_ms listener =
  let origin = Host_address.loopback_origin ~port:(Upgrade.listener_port listener) in
  let* () = check_ready ~clock ~origin ~base_path ~port listener in
  let* () = confirm_listener listener in
  let* cookie = Masc_cli_owner_upgrade.ensure_local_operator_session ~clock ~origin ~base_path in
  let body = Authz_local_operator.mcp_pat_issue_body ~name ~expires_at_ms in
  let post_pat cookie =
    let* () = confirm_listener listener in
    let headers = Masc_cli_owner_upgrade.session_headers ~origin cookie in
    Masc_http_client.post_sync
      ~clock
      ~timeout_sec:Masc_http_client.default_request_timeout_sec
      ~url:(origin ^ Login_pat_routes.path)
      ~headers
      ~body
      ()
  in
  let* status, response_body = post_pat cookie in
  let* status, response_body =
    if status = 401 && Authz_local_operator.has_key ~base_path
    then (
      let* () = confirm_listener listener in
      match Masc_cli_owner_upgrade.refresh_local_operator_session ~clock ~origin ~base_path with
      | Error _ -> Ok (status, response_body)
      | Ok refreshed -> post_pat refreshed)
    else Ok (status, response_body)
  in
  parse_issued_pat_response ~status response_body
;;

let issue_pat_offline ~base_path ~name ~expires_at_ms =
  with_lease ~base_path (fun () ->
    let config_dir = Env_config_core.masc_config_dir_opt () in
    Eio_main.run (fun _env ->
      Crypto_rng.ensure_default ();
      let* ensured = ensure_bootstrapped_multi_account ~base_path ~config_dir in
      let booted =
        match ensured with
        | `Bootstrapped booted | `Existing booted -> booted
      in
      let* zone =
        Result.map_error
          Authz_zone.open_error_to_string
          (Authz_zone.open_at_start ~changes:None
             ~now_ms
             ~log_path:(Authz_log.path_of_base_path ~base_path)
             ~store_path:(Authz_boot_mode_read.multi_account_external_store booted))
      in
      let* trusted = Result.map_error Authz_zone.uncertain_to_string (Authz_zone.read zone) in
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      match
        Authz_principal_state.find_identity
          state.Authz_state.principals
          Authz_external_identity.local_operator
      with
      | None ->
        Error
          (Printf.sprintf
             "this workspace has no host-local operator principal; issue a scoped PAT in Account → Tokens of the dashboard (%s) or use `masc auth service-credential issue`"
             Dashboard_link.(path Account))
      | Some user_id ->
        Result.map_error
          Authz_write.error_to_string
          (Authz_pat.issue
             ~name
             zone
             ~user_id
             ~draw:(fun () -> Random_id.hex ~bytes:16)
             ~scope:Authz_local_operator.mcp_pat_scope
             ~expires_at_ms)))
;;

(** [mcp_config ~base_path ~host ~port ~client_env ~expiring ~expiry_hours ~client]
    issues a Multi-Account scoped PAT for the local operator, named after
    [client], saves it to [<base_path>/.masc/auth/local-operator.pat], and prints
    the requested client configuration block ([env], [codex], or
    [claude-desktop]). Returns [0] on success, [2] for an unknown [client], and
    [1] on refusal. *)
let mcp_config ~base_path ~host ~port ~client_env ~expiring ~expiry_hours ~client =
  match Authz_local_operator.mcp_client_of_string client with
  | None ->
    Printf.eprintf "mcp-config: unknown client %S (use env, codex, or claude-desktop)\n%!" client;
    2
  | Some mcp_client ->
    let pat_name = Authz_local_operator.mcp_pat_name mcp_client in
    let issued =
      if not (is_valid_env_var client_env)
      then
        Error
          (Printf.sprintf
             "--client-env %S must be a valid POSIX environment variable name ([A-Za-z_][A-Za-z0-9_]*)"
             client_env)
      else
        let* expires_at_ms = resolve_pat_expiry_ms ~expiring ~expiry_hours in
        let* base_path = resolve_workspace_base_path base_path in
        let root = (Host_config.host ()).base_path_lease_root in
        let* owner =
          Upgrade.owner_without_making root ~base_path ~port
          |> Result.map_error Takeover.owner_capture_error_to_string
        in
        let* pat =
          match owner with
          | Upgrade.Server_here listener ->
            Masc_cli_owner_upgrade.with_http (fun _sw clock ->
              issue_pat_online ~clock ~base_path ~port ~name:pat_name ~expires_at_ms listener)
          | Upgrade.Unowned -> issue_pat_offline ~base_path ~name:pat_name ~expires_at_ms
          | (Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _) as other ->
            let lease_dir = Upgrade.lease_directory root ~base_path in
            Error (Upgrade.owner_sentence ~lease_dir ~base_path ~port other)
        in
        let* pat_file =
          Authz_local_operator.write_pat ~base_path pat
          |> Result.map_error Authz_local_operator.write_error_to_string
        in
        Ok (pat, pat_file)
    in
    (match issued with
     | Error message ->
       Printf.eprintf "mcp-config failed: %s\n%!" message;
       1
     | Ok (pat, pat_file) ->
       let advertised_host = Host_address.normalize_advertised_host host in
       let dashboard_url =
         Uri.make ~scheme:"http" ~host:advertised_host ~port ~path:"/" () |> Uri.to_string
       in
       let mcp_url =
         Uri.make ~scheme:"http" ~host:advertised_host ~port ~path:"/mcp" () |> Uri.to_string
       in
       let rendered =
         Authz_local_operator.render_mcp_client_config
           ~dashboard_url
           ~mcp_url
           ~token_env_var:client_env
           ~token:pat
           mcp_client
       in
       Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
       (match
          print_endline rendered;
          flush stdout
        with
        | () -> 0
        | exception Sys_error detail ->
          let pat_id = Authz_types.Pat_id.to_string (Authz_credential_token.Pat.id pat) in
          Printf.eprintf
            "mcp-config: PAT %s was issued and saved to %s, but stdout failed (%s); revoke it in %s%s if unused\n%!"
            pat_id
            pat_file
            detail
            (String.sub dashboard_url 0 (String.length dashboard_url - 1))
            Dashboard_link.(path Account);
          1))
;;

open Cmdliner

let login_json =
  let doc = "Emit machine-readable JSON instead of text output" in
  Arg.(value & flag & info ["json"] ~doc)

let login_cmd =
  let doc =
    "Verify or exchange the host-local Multi-Account operator session \
     (.masc/auth/local-operator.session) against this workspace, or \
     auto-bootstrap a fresh workspace offline, and print dashboard / accounts \
     / MCP URLs without exposing secret bytes."
  in
  let info = Cmd.info "login" ~doc in
  let run base_path port as_json = login ~base_path ~port ~as_json in
  Cmd.v info Term.(const run $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ login_json)

(* One-touch "connect your MCP client": issues a Multi-Account scoped PAT for
   the workspace's local operator (online via POST /api/v1/auth/pats when the
   server runs, or offline via Authz_pat.issue under the BasePath lease when
   stopped), persists it at 0600 in .masc/auth/local-operator.pat, and wraps it
   in a ready client-config block. *)
let mcp_config_client_env =
  let doc =
    "POSIX env var name your MCP client reads to pick up the issued scoped \
     PAT. Rendered into the emitted config."
  in
  Arg.(value & opt string Env_config_core.client_token_env_key
       & info ["client-env"] ~docv:"VAR" ~doc)

let mcp_config_expiring =
  let doc =
    "Issue a 24-hour expiring scoped PAT instead of a non-expiring one. \
     Cannot be combined with --expiry-hours."
  in
  Arg.(value & flag & info ["expiring"] ~doc)

let mcp_config_expiry_hours =
  let doc =
    "Issue a scoped PAT that expires this many hours from now. Accepts \
     1..8760; cannot be combined with --expiring."
  in
  Arg.(value & opt (some int) None & info ["expiry-hours"] ~docv:"HOURS" ~doc)

let mcp_config_client =
  let doc =
    "Which config block to emit: env (shell exports, any bearer-env client), \
     codex (bearer-env TOML), or claude-desktop (mcp-remote JSON)."
  in
  Arg.(value & opt string "env" & info ["client"] ~docv:"CLIENT" ~doc)

let mcp_config_cmd =
  let doc =
    "Issue a Multi-Account scoped PAT and print a ready MCP client config so \
     a client can connect without hand-wiring the URL, token, and header."
  in
  let info = Cmd.info "mcp-config" ~doc in
  let run base_path host port client_env expiring expiry_hours client =
    mcp_config
      ~base_path ~host ~port ~client_env ~expiring ~expiry_hours ~client
  in
  Cmd.v info
    Term.(
      const run $ Masc_cli_workspace.base_path $ Masc_cli_workspace.host $ Masc_cli_workspace.port $ mcp_config_client_env
      $ mcp_config_expiring $ mcp_config_expiry_hours $ mcp_config_client)
