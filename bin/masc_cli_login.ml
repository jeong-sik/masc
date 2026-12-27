(* See the interface. *)

module Upgrade = Server_upgrade_preparation
module Takeover = Server_startup_takeover

open Result.Syntax
let now_ms () = int_of_float (Unix.gettimeofday () *. 1000.)

let with_lease ~base_path f =
  match Takeover.acquire_owner_lease (Host_config.host ()).base_path_lease_root base_path with
  | Takeover.Base_path_already_owned { owner; lock_path } ->
    Error (Takeover.base_path_contention_message ~base_path ~lock_path owner)
  | Takeover.Base_path_rejected rejection ->
    Error (Takeover.base_path_lock_rejection_to_string rejection)
  | Takeover.Base_path_acquired lease ->
    Fun.protect ~finally:(fun () -> Takeover.release_base_path_lease lease) (fun () -> f ())
;;

let check_ready ~clock listener =
  let port = Upgrade.listener_port listener in
  match
    Masc_http_client.get_sync
      ~clock
      ~timeout_sec:Masc_http_client.default_request_timeout_sec
      ~url:(Host_address.loopback_origin ~port ^ Server_health_paths.readiness)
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
         (Upgrade.listener_base_path listener)
         (Upgrade.listener_pid listener)
         port)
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

let verify_running_login ~clock listener =
  let* () = check_ready ~clock listener in
  let* (_ : Authz_browser_session.Cookie.t) =
    Masc_cli_owner_upgrade.working_local_operator_session ~clock listener
  in
  Ok "verified"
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
    let root = (Host_config.host ()).base_path_lease_root in
    let* owner =
      Upgrade.owner_without_making root ~base_path ~port
      |> Result.map_error Takeover.owner_capture_error_to_string
    in
    let* session_status =
      match owner with
      | Upgrade.Server_here listener ->
        Masc_cli_owner_upgrade.with_http (fun _sw clock -> verify_running_login ~clock listener)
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

open Cmdliner

let login_json =
  let doc = "Emit machine-readable JSON instead of text output" in
  Arg.(value & flag & info ["json"] ~doc)

let login_cmd =
  let doc =
    "Check that the host-local Multi-Account operator session \
     (.masc/auth/local-operator.session) still works on this workspace and \
     sign in again only when it does not, or auto-bootstrap a fresh workspace \
     offline, and print dashboard / accounts / MCP URLs without exposing \
     secret bytes."
  in
  let info = Cmd.info "login" ~doc in
  let run base_path port as_json = login ~base_path ~port ~as_json in
  Cmd.v info Term.(const run $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ login_json)
