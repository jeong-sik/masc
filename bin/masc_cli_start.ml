(* See the interface. *)

open Cmdliner
module Build_identity = Masc.Build_identity

(* The spellings of the [masc start] flags a terminal's supervisor hands on
   to the server it starts (RFC-0470 §4.2). *)
let accept_store_quarantine_flag = Masc.Keeper_store_boot_reconcile.accept_quarantine_flag
let record_default_flag = "record-default"
let wait_for_previous_owner_flag = "wait-for-previous-owner"
let build_provenance_path_flag = "build-provenance-path"
let build_provenance_sha256_flag = "build-provenance-sha256"
let build_provenance_device_flag = "build-provenance-device"
let build_provenance_inode_flag = "build-provenance-inode"

let accept_store_quarantine =
  let doc =
    Printf.sprintf
      "Let boot move aside every file this build cannot decode in the stores boot refuses on, and start those keepers with empty stores. Without this flag boot refuses to start while such a file exists and prints each path with its rejection (RFC-0420). Files of other stores stay in place, including those only %s reads. The deployment preflight never passes it: it refuses the same files before the executable is replaced or started."
      Masc.Keeper_store_boot_reconcile.validate_stores_command
  in
  Arg.(value & flag & info [ accept_store_quarantine_flag ] ~doc)

let record_default =
  let doc =
    "Record this workspace as the default for later commands (in \
     XDG_CONFIG_HOME/masc/default-base-path, else ~/.config). Off by default: \
     a temporary server workspace must not overwrite the machine's default."
  in
  Arg.(value & flag & info [ record_default_flag ] ~doc)

let previous_owner =
  let doc =
    "When another process holds this workspace, wait for it to exit instead \
     of refusing to start. Nothing is signalled: `masc restart` passes this \
     after it has asked the running server to stop."
  in
  Term.(const (function true -> Masc_server_process.Wait_for_previous_owner
      | false -> Masc_server_process.Refuse_previous_owner)
    $ Arg.(value & flag & info [ wait_for_previous_owner_flag ] ~doc))

(* The sidecar that says how this executable was built, and what it must be. *)
type provenance =
  { path : string
  ; sha256 : string
  ; device : int
  ; inode : int
  }

let provenance =
  let option_of option_name kind docv doc =
    Arg.(value & opt (some kind) None & info [ option_name ] ~docv ~doc)
  in
  let all_or_none path sha256 device inode =
    match path, sha256, device, inode with
    | None, None, None, None -> `Ok None
    | Some path, Some sha256, Some device, Some inode ->
      `Ok (Some { path; sha256; device; inode })
    | (None | Some _), (None | Some _), (None | Some _), (None | Some _) ->
      `Error
        ( false
        , "all build provenance path, SHA-256, device, and inode fields must be provided \
           together" )
  in
  Term.(
    ret
      (const all_or_none
       $ option_of build_provenance_path_flag Arg.string "PATH"
           "Absolute content-addressed executable provenance sidecar path"
       $ option_of build_provenance_sha256_flag Arg.string "SHA256"
           "Expected SHA-256 of --build-provenance-path"
       $ option_of build_provenance_device_flag Arg.int "DEVICE"
           "Expected device number of --build-provenance-path"
       $ option_of build_provenance_inode_flag Arg.int "INODE"
           "Expected inode number of --build-provenance-path"))

(* What a start says beyond where to serve. *)
type options =
  { accept_store_quarantine : bool
  ; provenance : provenance option
  ; record_default : bool
  ; previous_owner : Masc_server_process.previous_owner
  }

let options previous_owner =
  let make accept_store_quarantine provenance record_default previous_owner =
    { accept_store_quarantine; provenance; record_default; previous_owner }
  in
  Term.(const make $ accept_store_quarantine $ provenance $ record_default $ previous_owner)

let long_flag name = "--" ^ name

let provenance_flags = function
  | None -> []
  | Some { path; sha256; device; inode } ->
    [ long_flag build_provenance_path_flag; path
    ; long_flag build_provenance_sha256_flag; sha256
    ; long_flag build_provenance_device_flag; string_of_int device
    ; long_flag build_provenance_inode_flag; string_of_int inode
    ]

let bind_provenance = function
  | None -> Ok ()
  | Some { path; sha256; device; inode } ->
    Build_identity.bind_executable_provenance ~path ~sha256 ~device ~inode
    |> Result.map_error (fun message ->
      Printf.sprintf "invalid build provenance: %s" message, Cmd.Exit.some_error)

(* RFC-0470 §4.2 (#38700). A server that holds the terminal it was started
   from stops whole once any of its children reads that terminal from the
   background. So a start that has a terminal does not serve: it starts the
   server in a session of its own and stays on the terminal, showing the
   server's output and passing ^C and hangup on as SIGTERM. The workspace is
   resolved here only to name it to the server, which takes it itself. *)
let supervise_from_terminal ~host ~port ~base_path options =
  let workspace =
    Server_base_path_guard.exit_on_no_workspace
      (Server_base_path_guard.startup_root ~cli_base_path:base_path)
  in
  (* The server reads the root as --base-path, a flag. A root found from the
     record was not written to the record again, so it still is not. *)
  let record_default_flags =
    match options.record_default, workspace.Workspace_root.source with
    | true, (Workspace_root.Flag | Workspace_root.Current_directory) ->
      [ long_flag record_default_flag ]
    | true, Workspace_root.Recorded _
    | false, (Workspace_root.Flag | Workspace_root.Current_directory
             | Workspace_root.Recorded _) -> []
  in
  let flags =
    (match options.previous_owner with
     | Masc_server_process.Wait_for_previous_owner -> [ long_flag wait_for_previous_owner_flag ]
     | Masc_server_process.Refuse_previous_owner -> [])
    @ (if options.accept_store_quarantine then [ long_flag accept_store_quarantine_flag ] else [])
    @ record_default_flags
    @ provenance_flags options.provenance
  in
  match
    Masc_server_lifecycle.supervise ~masc_bin:Build_identity.resolved_executable_path ~flags
      ~base_path:workspace.Workspace_root.root ~host ~port ~env:(Unix.environment ())
      ~into:Unix.stdout ~notices:Unix.stderr
  with
  | Ok ended -> Masc_server_lifecycle.exit_code ended
  | Error message ->
    Printf.eprintf "masc start: the server could not be started: %s\n%!" message;
    Cmd.Exit.some_error

let serve ~host ~port ~base_path options =
  Masc_server_process.run ~record_default:options.record_default
    ~previous_owner:options.previous_owner
    ~prepare_identity:(fun () ->
      Masc_server_process.initialize_served_identity ();
      bind_provenance options.provenance)
    ~host ~port ~base_path
    ~accept_store_quarantine:options.accept_store_quarantine ();
  Cmd.Exit.ok

(* Decided before the workspace lease and the Eio runtime: only the server
   takes either. *)
let run host port base_path options =
  match Masc_server_lifecycle.controlling_terminal () with
  | Masc_server_lifecycle.No_controlling_terminal -> serve ~host ~port ~base_path options
  | Masc_server_lifecycle.Controlling_terminal ->
    supervise_from_terminal ~host ~port ~base_path options

let cmd =
  let doc =
    "Start the MASC MCP server (HTTP/SSE). What `masc` with no subcommand does \
     everywhere except an interactive terminal, where the bare name opens the \
     fleet TUI instead. Use this name whenever the server is what you want. \
     Run from a terminal, it starts the server without that terminal and stays \
     to show its output; Ctrl-C or closing the terminal stops the server."
  in
  Cmd.v (Cmd.info "start" ~doc)
    Term.(const run $ Masc_cli_workspace.host $ Masc_cli_workspace.port
          $ Masc_cli_workspace.requested_base_path $ options previous_owner)

let path_is_executable candidate =
  match Unix.access candidate [ Unix.X_OK ] with
  | () -> true
  | exception Unix.Unix_error _ -> false

let run_front_door host requested_port base_path options =
  let deployment_flags_present =
    options.record_default
    || options.accept_store_quarantine
    || Option.is_some options.provenance
  in
  (* Routing only constructs an unused TUI argv. Resolve the workspace's saved
     endpoint only after the interactive journey has chosen its workspace: an
     explicit --host is compared with MASC_HOST or the address this build
     ships, and the workspace's runtime.toml is not read here. *)
  let default_host = Env_config.Transport.host () in
  let ( let* ) resolved serve =
    match resolved with
    | Ok value -> serve value
    | Error message -> prerr_endline message; 1
  in
  let port_error = Result.map_error Workspace_connection.error_message in
  let* routing_port =
    port_error
      (Workspace_connection.resolve ~base_path:None ~cli:requested_port
         ~environment:(Env_config_core.raw_value_opt Env_config_core.http_port_env_key))
  in
  let serve () =
    let* port = port_error (Masc_cli_workspace.resolve_connection_port base_path requested_port) in
    let* host =
      Server_bootstrap_http.resolve_host ~flag:host
        ~base_path:(Masc_cli_workspace.selected_base_path base_path)
    in
    run host (Workspace_connection.to_int port) base_path options
  in
  let unchosen_workspace () =
    match Workspace_root.resolve_current ~flag:base_path with
    | Ok workspace ->
      (match Workspace_root.choice_of workspace with
       | Workspace_root.Named_by_operator -> None
       | Workspace_root.Current_directory_only -> Some workspace)
    | Error
        ( Workspace_root.Not_created _ | Workspace_root.No_workspace _
        | Workspace_root.Unanchored _ ) -> None
  in
  match
    Masc_front_door.decide
      ~interactive:(Masc_cli_workspace.stdio_is_a_terminal ())
      ~host:(Option.value host ~default:default_host)
      ~default_host
      ~deployment_flags_present
      ~port:(Workspace_connection.to_int routing_port)
      ~base_path
      ~executable_name:Sys.executable_name
      ~path_env:(Sys.getenv_opt "PATH")
      ~is_executable:path_is_executable
  with
  | Masc_front_door.Open_tui _ ->
    let opening =
      match unchosen_workspace () with
      | None -> Masc_cli_onboarding.Resume
      | Some _ -> Masc_cli_onboarding.Resume_once_confirmed
    in
    Masc_cli_onboarding.run ~base_path ~port:requested_port (Journey opening)
  | Masc_front_door.Serve_without_tui ->
    (match unchosen_workspace () with
     | None -> serve ()
     | Some workspace -> prerr_endline (Workspace_root.unchosen_message workspace); 1)
  | Masc_front_door.Serve -> serve ()

let front_door =
  Term.(const run_front_door $ Masc_cli_workspace.host_argument $ Masc_cli_workspace.port_argument
        $ Masc_cli_workspace.requested_base_path
        $ options (const Masc_server_process.Refuse_previous_owner))

let schema_observe_cmd =
  let module Observation = Schema_observation in
  let mode =
    Arg.(required & opt (some (enum
      [ "disabled", Observation.Disabled
      ; "identity", Observation.Identity_only
      ; "timed", Observation.Timed ])) None
      & info ["observation-mode"] ~docv:"MODE"
          ~doc:"Schema diagnostic mode: disabled, identity, or timed.")
  in
  let directory =
    Arg.(required & opt (some string) None
      & info ["observation-directory"] ~docv:"NEW_DIRECTORY"
          ~doc:"Create an exclusive diagnostic output directory after startup handoff. After owned server work settles, write report.json. A forced exit leaves no final report.")
  in
  let run mode directory host port = function
    | None ->
      prerr_endline "schema-observe requires an explicit --base-path for its owned workspace";
      Cmd.Exit.cli_error
    | Some workspace ->
      Masc_server_process.run ~schema_observation:(mode, directory)
        ~prepare_identity:(fun () -> Masc_server_process.initialize_served_identity (); Ok ())
        ~host ~port ~base_path:(Some workspace) ~accept_store_quarantine:false ();
      Cmd.Exit.ok
  in
  Cmd.v (Cmd.info "schema-observe"
    ~doc:"Run an owned server experiment and record actual schema work until shutdown.")
    Term.(const run $ mode $ directory $ Masc_cli_workspace.host $ Masc_cli_workspace.port $ Masc_cli_workspace.requested_base_path)
