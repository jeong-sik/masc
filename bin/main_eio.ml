(** MASC MCP Server - Eio Native Entry Point
    MCP Streamable HTTP Transport with Eio concurrency (OCaml 5.x)

    Uses h2-eio for HTTP/2 with unlimited SSE streams per connection.
    HTTP/2 multiplexing eliminates browser's 6-connection-per-domain limit.
*)

open Cmdliner

(** Module aliases *)
module Http = Masc.Http_server_eio
module Mcp_server = Masc.Mcp_server
module Mcp_eio = Masc.Mcp_server_eio
module Workspace = Masc.Workspace
module Workspace_utils = Workspace_utils
module Keeper_meta_store = Masc.Keeper_meta_store
module Keeper_microvm_backend = Masc.Keeper_microvm_backend
module Keeper_config = Masc.Keeper_config
module Keeper_meta_contract = Masc.Keeper_meta_contract
module Keeper_runtime = Masc.Keeper_runtime
module Keeper_github_identity = Masc.Keeper_github_identity
module Keeper_github_login_lane = Masc.Keeper_github_login_lane
module Tool_operator = Masc.Tool_operator
module Operator_control = Operator_control
module Dashboard_execution = Dashboard_execution
module Build_identity = Masc.Build_identity
module Server_scheduler_eintr = Masc.Server_scheduler_eintr
module Server_startup_state = Masc.Server_startup_state
module Installed_dashboard = Masc.Installed_dashboard
module Keeper_status_bridge = Masc.Keeper_status_bridge
module Keeper_tool_call_log = Masc.Keeper_tool_call_log
module Graphql_api = Masc.Graphql_api
module Types = Masc_domain
module Tempo = Masc.Tempo
module Board = Masc.Board
module Board_curation = Masc.Board_curation
module Board_dispatch = Masc.Board_dispatch
module Task = Masc.Task
module Http_negotiation = Mcp_transport_protocol.Http_negotiation
module Progress = Masc.Progress
module Sse = Masc.Sse
module Safe_ops = Safe_ops
module Tool_board = Board_tool
module Transport_metrics = Masc.Transport_metrics
module Server_mcp_transport_http = Server_mcp_transport_http
module Server_mcp_transport_http_conn = Server_mcp_transport_http_conn

let () =
  Masc.Shutdown_hooks.register_sse_cleanup (fun () ->
    let closed = Sse.close_all_clients () in
    closed, Server_mcp_transport_http_conn.active_session_count ())


(* ============================================ *)
(* Extracted modules (lib/)                      *)
(* ============================================ *)
include Masc.Server_utils
include Server_auth
include Server_voice_config
include Server_dashboard_http
module Server_h2_gateway = Server_h2_gateway
module Server_runtime_bootstrap = Server_runtime_bootstrap
module Server_routes_http_runtime = Server_routes_http_runtime
module Server_startup_takeover = Server_startup_takeover

(** Graceful shutdown exception.

    Raised from the main [Switch.run] fiber after shutdown phases complete.
    This causes [Eio.Switch.run] to fail the switch, which cancels every
    remaining background fiber and waits for them to finish.  Returning
    normally would leave non-daemon background fibers running and make
    [Switch.run] wait forever.  Declared above [run_server] so its catch
    can use it in the benign-termination leaf list, which must match
    [start]'s benign arm exactly. *)
exception Graceful_shutdown

(** Main server loop *)
let run_server ~sw ~runtime_sw ~env ~address ~port ~judged ~input_base_path ~on_ready ~accept_store_quarantine =
  (* Service fibers attach to the session switch. Graceful shutdown fails
     that switch after the signal handler finishes its phases. Codec workers
     and the CPU pools belong to the outer runtime switch, so they remain
     available until every cancelled service has finished its cleanup. *)
  try
    Server_runtime_bootstrap.run ~sw ~runtime_sw ~env ~address ~port ~judged
      ~input_base_path ~on_ready ~accept_store_quarantine ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn
    when not
           (Masc.Shutdown.is_benign_termination
              ~benign:(function
                | Graceful_shutdown | Eio.Cancel.Cancelled _ -> true
                | _ -> false)
              exn) ->
    Log.Server.error "[main] the server stopped with an exception: %s" (Printexc.to_string exn);
    (* A fatal server error must still end the process. The re-raise below
       crosses [Server_session_switch.run]'s switch teardown, which waits for
       every fiber on the session switch — including the
       owner-initialization fiber that [Server_runtime_bootstrap.run]
       forks before serving starts. When that fiber sits in a non-cancellable
       stretch, teardown outlives the error and the [FATAL] handler in [start]
       is never reached: the process keeps booting with its port held (run
       44946173785, head 21a49d25, "the server went on booting with its port
       held"; the same case hung 600s at 3b90e7a). Arm the existing process
       deadline watchdog so a fatal error always exits nonzero even when
       teardown stalls.

       A normal graceful shutdown must not arm it: failing the session switch
       to end shutdown cancels in-flight fibers, and a cancellable finalizer
       then surfaces [Fun.Finally_raised Cancelled] or an [Eio.Exn.Multiple]
       of such members into this arm. [is_benign_termination] unwraps those
       structures, and the benign leaf list — [Graceful_shutdown] and
       [Cancelled] — is exactly the leaf list [start]'s benign arm uses, so
       benign wrappers fall through to the arm below and re-raise silently;
       [start] still ends the shutdown with "shutdown complete". The deadline
       is the normal force budget [force_timeout_s] plus 5s: it only bounds
       an abnormal fatal unwind, never a clean shutdown, and deriving it
       keeps the two budgets from silently crossing if one changes later. *)
    let (_ : Masc.Shutdown.watchdog) =
      Masc.Shutdown.start_process_deadline_watchdog_or_exit
        ~timeout_s:(Masc.Shutdown.default_config.force_timeout_s +. 5.0)
    in
    raise exn
  | exn -> raise exn

(** CLI options *)
let port_argument =
  Arg.(value & opt (some int) None & info ["p"; "port"] ~docv:"PORT"
    ~doc:"HTTP port resolution order (explicit flag, MASC_HTTP_PORT, saved workspace port, then the default port).")

let host_argument =
  let doc =
    "Host/IP to bind. Without it: MASC_HOST, then [transport] host of the workspace's runtime.toml, then the runtime.toml this masc build carries."
  in
  Arg.(value & opt (some string) None & info ["host"] ~docv:"HOST" ~doc)

let run_base_path =
  Arg.(value & opt (some string) None & info ["base-path"] ~docv:"PATH"
    ~doc:"Workspace root; runtime state lives under its .masc directory.")
(* In-process readers find the workspace the process adopted. Without this, a
   workspace found from the cwd would reach the command and then be lost to
   every reader below it. *)
let publish_workspace_root (workspace : Workspace_root.t) =
  Workspace_root.adopt workspace

(* voice-verify can run without a workspace. When one is available, its
   runtime.toml must come from the same workspace as voice-local-setup. *)
let requested_workspace_published =
  Term.(ret (const (fun requested ->
    match Workspace_root.resolve_current ~flag:requested with
    | Ok workspace -> publish_workspace_root workspace; `Ok ()
    | Error (Workspace_root.No_workspace _) -> `Ok ()
    | Error (Workspace_root.Unanchored _ as error) ->
      `Error (false, Workspace_root.error_message error)) $ run_base_path))

(* Every command that takes a workspace resolves it here, in Workspace_root's
   order, so `masc init` run inside a workspace finds it the way `masc start` does. *)
let base_path =
  Term.(ret (const (fun requested ->
    match Workspace_root.resolve_current ~flag:requested with
    | Ok workspace ->
      publish_workspace_root workspace;
      `Ok workspace.Workspace_root.root
    | Error error -> `Error (false, Workspace_root.error_message error)) $ run_base_path))
let selected_base_path requested =
  match Workspace_root.resolve_current ~flag:requested with
  | Ok workspace -> Some workspace.Workspace_root.root
  | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _) -> None
let resolve_connection_port requested cli =
  Workspace_connection.resolve ~base_path:(selected_base_path requested) ~cli
    ~environment:(Env_config_core.raw_value_opt Env_config_core.http_port_env_key)
(* A port flag resolved in [Workspace_connection.resolve]'s order, so every
   command that names a port finds the same server. *)
let resolved_port argument = Term.(ret (const (fun requested cli -> match resolve_connection_port requested cli with
  | Ok value -> `Ok (Workspace_connection.to_int value)
  | Error error -> `Error (false, Workspace_connection.error_message error)) $ run_base_path $ argument))
let port = resolved_port port_argument
(* A host flag resolved in the order the server binds, so every command that
   names a host finds the address the server took. *)
let resolved_host argument = Term.(ret (const (fun requested flag ->
  match Server_bootstrap_http.resolve_host ~flag ~base_path:(selected_base_path requested) with
  | Ok host -> `Ok host
  | Error message -> `Error (false, message)) $ run_base_path $ argument))
let host = resolved_host host_argument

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

let record_default_arg =
  let doc =
    "Record this workspace as the default for later commands (in \
     XDG_CONFIG_HOME/masc/default-base-path, else ~/.config). Off by default: \
     a temporary server workspace must not overwrite the machine's default."
  in
  Arg.(value & flag & info [ record_default_flag ] ~doc)

(* What `masc start` does when another process holds this workspace. *)
type previous_owner =
  | Refuse_previous_owner
  | Wait_for_previous_owner

let previous_owner_arg =
  let doc =
    "When another process holds this workspace, wait for it to exit instead \
     of refusing to start. Nothing is signalled: `masc restart` passes this \
     after it has asked the running server to stop."
  in
  Term.(const (function true -> Wait_for_previous_owner | false -> Refuse_previous_owner)
    $ Arg.(value & flag & info [ wait_for_previous_owner_flag ] ~doc))

let build_provenance_path =
  let doc = "Absolute content-addressed executable provenance sidecar path" in
  Arg.(value & opt (some string) None & info [ build_provenance_path_flag ] ~docv:"PATH" ~doc)

let build_provenance_sha256 =
  let doc = "Expected SHA-256 of --build-provenance-path" in
  Arg.(value & opt (some string) None & info [ build_provenance_sha256_flag ] ~docv:"SHA256" ~doc)

let build_provenance_device =
  let doc = "Expected device number of --build-provenance-path" in
  Arg.(value & opt (some int) None & info [ build_provenance_device_flag ] ~docv:"DEVICE" ~doc)

let build_provenance_inode =
  let doc = "Expected inode number of --build-provenance-path" in
  Arg.(value & opt (some int) None & info [ build_provenance_inode_flag ] ~docv:"INODE" ~doc)

let login_json =
  let doc = "Emit machine-readable JSON instead of text output" in
  Arg.(value & flag & info ["json"] ~doc)

let mcp_config_expiry_hours =
  let doc =
    "Issue a scoped PAT that expires this many hours from now. Accepts \
     1..8760; cannot be combined with --expiring."
  in
  Arg.(value & opt (some int) None & info ["expiry-hours"] ~docv:"HOURS" ~doc)

let announce_wait_for_previous_owner ~base_path owner =
  let recorded =
    match owner with
    | Server_startup_takeover.Owner_this_process pid
    | Server_startup_takeover.Owner_recorded pid -> Printf.sprintf "PID %d" pid
    | Server_startup_takeover.Owner_unnamed -> "an unnamed process"
  in
  Log.legacy_stderr ~level:Log.Info ~module_name:"Server"
    (Printf.sprintf
       "Waiting for the previous owner of %s (the lease records %s) to exit. \
        Nothing is signalled from here; stopping this process ends the wait."
       base_path recorded)

let acquire_base_path_lock ~previous_owner ~lease_root base_path =
  let acquired =
    match
      Server_startup_takeover.lease_run_dir lease_root ~base_path, previous_owner
    with
    | Error rejection, (Refuse_previous_owner | Wait_for_previous_owner) ->
      Server_startup_takeover.Base_path_rejected rejection
    | Ok run_dir, Refuse_previous_owner ->
      Server_startup_takeover.acquire_base_path_lock ~run_dir base_path
    | Ok run_dir, Wait_for_previous_owner ->
      (match
         Server_startup_takeover.acquire_base_path_lock_after_owner_exits ~run_dir
           ~on_wait:(announce_wait_for_previous_owner ~base_path) base_path
       with
       | Ok acquired -> acquired
       | Error (Server_startup_takeover.Another_replacement_waits { waiter; waiter_path }) ->
         let named =
           match Server_startup_takeover.base_path_owner_pid waiter with
           | Some pid -> Printf.sprintf "PID %d" pid
           | None -> "an unnamed process"
         in
         Log.legacy_stderr ~level:Log.Error ~module_name:"Server"
           (Printf.sprintf
              "[FATAL] Another replacement (%s, %s) already waits for the previous \
               owner of %s; it starts once that owner exits. This process waits for \
               nothing and exits."
              named (Filename.quote waiter_path) base_path);
         exit 1)
  in
  match acquired with
  | Server_startup_takeover.Base_path_acquired lease -> lease
  | Server_startup_takeover.Base_path_already_owned { owner; lock_path } ->
      let detail =
        Server_startup_takeover.base_path_contention_message
          ~base_path ~lock_path owner
      in
      Log.legacy_stderr ~level:Log.Error ~module_name:"Server"
        ("[FATAL] " ^ detail);
      exit 1
  | Server_startup_takeover.Base_path_rejected rejection ->
      Log.legacy_stderr ~level:Log.Error ~module_name:"Server"
        (Printf.sprintf
           "[FATAL] BasePath ownership boundary rejected %s: %s"
           base_path
           (Server_startup_takeover.base_path_lock_rejection_to_string rejection));
      exit 1

(* Pre-Keeper boot sweeps run under the held BasePath writer lease, before any
   engine or Keeper fiber can start. [Server_accounts] runs its Keeper
   definition/journal checks later, while these 4 passes (retained checkpoints,
   checkpoint objects, original request bodies inventory, and settled archive)
   run cleanly before any Keeper resumes. *)
let sweep_pre_keeper_state (judged : Server_runtime_bootstrap.judged) =
  let canonical_base_path =
    Authz_boot_mode_read.multi_account_base_path judged.Server_runtime_bootstrap.booted
  in
  (* The BasePath writer lease is held and no keeper has started, so no
     retention is between writing its file and committing the execution that
     names it. *)
    (let runtime_root =
       (Workspace.backend_config_for canonical_base_path).Backend_types.base_path
     in
     (* Optional cleanup: an exception from it is logged, never a failed boot. *)
     (match Masc.Keeper_retained_checkpoint_sweep.run ~runtime_root with
      | exception exn ->
        Log.Server.warn "[Startup] retained checkpoint sweep raised: %s"
          (Printexc.to_string exn)
      | Error error ->
        Log.Server.warn "[Startup] retained checkpoint sweep skipped: %s"
          (Masc.Keeper_retained_checkpoint_sweep.error_to_string error)
      | Ok { live_references; removed; removed_bytes; failures } ->
        Log.Server.info
          "[Startup] retained checkpoint sweep: removed=%d bytes=%d live_references=%d failures=%d"
          removed removed_bytes live_references (List.length failures);
        List.iter
          (fun failure -> Log.Server.warn "[Startup] retained checkpoint sweep: %s" failure)
          failures);
     (* After the retained sweep, so the accepted checkpoints it removed are no
        longer roots. Optional cleanup, logged as the one above. *)
     let started = Unix.gettimeofday () in
     match
       Masc.Keeper_checkpoint_object_sweep.run ~runtime_root
         ~memory_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:canonical_base_path)
     with
     | exception exn ->
       Log.Server.warn "[Startup] checkpoint object sweep raised: %s" (Printexc.to_string exn)
     | Error error ->
       Log.Server.warn "[Startup] checkpoint object sweep skipped: %s"
         (Masc.Keeper_checkpoint_object_sweep.error_to_string error)
     | Ok { sessions; roots; kept; removed; removed_bytes; failures } ->
       Log.Server.info
         "[Startup] checkpoint object sweep: sessions=%d roots=%d kept=%d removed=%d bytes=%d failures=%d elapsed_s=%.3f"
         sessions roots kept removed removed_bytes (List.length failures)
         (Unix.gettimeofday () -. started);
       List.iter
         (fun failure -> Log.Server.warn "[Startup] checkpoint object sweep: %s" failure)
         failures);
    (* The process lease is held and no original-request writer has started. *)
    let original_inventory_started = Unix.gettimeofday () in
    let original_inventory_elapsed () = max 0. (Unix.gettimeofday () -. original_inventory_started) in
    (match Masc.Lane_addon_original_body_inventory.run_at_startup ~base_path:canonical_base_path with
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception _ ->
       Log.Server.warn "[Startup] original request body inventory unavailable elapsed_s=%.3f"
         (original_inventory_elapsed ())
     | Error error ->
       Log.Server.warn "[Startup] original request body inventory unavailable elapsed_s=%.3f: %s"
         (original_inventory_elapsed ()) (Masc.Lane_addon_original_body_inventory.error_to_string error)
     | Ok report ->
       let message = Printf.sprintf
         "[Startup] original request body inventory: live_unprotected_files=%d live_unprotected_logical_bytes=%Ld protected_digests=%d elapsed_s=%.3f"
         report.unprotected_files report.unprotected_logical_bytes report.protected_digests
         (original_inventory_elapsed ()) in
       if report.unprotected_files > 0 then Log.Server.warn "%s" message else Log.Server.info "%s" message);
    (* The settled-archive pass deletes under the same
       lease, before any settle can run. *)
    let sweep_started = Unix.gettimeofday () in
    (match Server_settled_archive_sweep.run_at_startup ~base_path:canonical_base_path with
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       Log.Server.warn "[Startup] settled archive sweep unavailable elapsed_s=%.3f: %s"
         (Unix.gettimeofday () -. sweep_started) (Printexc.to_string exn)
     | Error error ->
       Log.Server.warn "[Startup] %s elapsed_s=%.3f"
         (Server_settled_archive_sweep.error_to_string error) (Unix.gettimeofday () -. sweep_started)
     | Ok report ->
       Log.Server.info
         "[Startup] settled archive sweep: live_records=%d named_ids=%d kept_records=%d removed_records=%d removed_record_bytes=%Ld removed_bodies=%d removed_body_bytes=%Ld elapsed_s=%.3f"
         report.live_records report.named_ids report.kept_records report.removed_records
         report.removed_record_bytes report.removed_bodies report.removed_body_bytes
         (Unix.gettimeofday () -. sweep_started))
;;

(* [prepare_identity] runs in the process that serves, after the runtime events
   step: that step may exec this binary again, and the work done before it is
   done twice. Hashing the executable and probing the repository belong to the
   serving process only (#48156). *)
let run_cmd ?schema_observation ?(record_default = false) ?(previous_owner = Refuse_previous_owner) ~prepare_identity ~executable_path host port cli_base_path accept_store_quarantine =
  Printexc.record_backtrace true;
  (* Before the server opens anything it waits on: on macOS a descriptor
     numbered OPEN_MAX or above makes the scheduler's poll(2) fail with
     EINVAL and the server exit (#54638). Past the lowered limit an open
     fails with EMFILE in the operation that asked. *)
  (match Nofile_poll_ceiling.apply () with
   | Nofile_poll_ceiling.No_poll_ceiling | Nofile_poll_ceiling.Within_poll_ceiling -> ()
   | Nofile_poll_ceiling.Lowered_to_poll_ceiling { previous_soft; ceiling } ->
     Log.Server.info
       "open-file soft limit lowered from %d to %d: poll(2) here refuses descriptor numbers at or above %d"
       previous_soft ceiling ceiling);
  (* Read before the workspace directory is created or its lease taken, so a
     host the socket cannot bind leaves nothing behind. *)
  let bind_address =
    match Server_bootstrap_http.parse_bind_address host with
    | Ok address -> address
    | Error error ->
      Printf.eprintf
        "[FATAL] %s\n%!"
        (Server_bootstrap_http.bind_address_error_to_string error);
      exit 1
  in
  let workspace =
    Server_base_path_guard.exit_on_no_workspace
      (Server_base_path_guard.startup_root ~cli_base_path)
  in
  let raw_base_path = workspace.Workspace_root.requested in
  let normalized_base_path = workspace.Workspace_root.root in
  let stripped_base_path =
    Env_config.strip_path_trailing_slashes (String.trim raw_base_path)
  in
  (* Preserve support for a not-yet-created explicit workspace root, then
     freeze one canonical identity before acquiring any ownership lease or
     constructing paths that survive startup. *)
  Fs_compat.mkdir_p normalized_base_path;
  let canonical_base_path =
    match Server_base_path_guard.canonicalize_existing normalized_base_path with
    | Ok canonical -> canonical
    | Error error ->
      Printf.eprintf
        "%s\n"
        (Server_base_path_guard.format_canonicalization_error error);
      exit 1
  in
  let on_ready () =
    if record_default then
    (match workspace.Workspace_root.source with
     | Workspace_root.Flag | Workspace_root.Current_directory ->
       (match Env_config.record_default_base_path canonical_base_path with
        | Env_config.Recorded _ -> ()
        | Env_config.No_record_location ->
          Log.Server.warn
            "default workspace not recorded: no absolute XDG_CONFIG_HOME and no HOME are set; pass --base-path to later commands"
        | Env_config.Refused_under_test ->
          Log.Server.warn
            "default workspace not recorded: a test executable does not write the operator's default"
        | Env_config.Record_failed { record; reason } ->
          Log.Server.warn
            "default workspace not recorded: could not write %s (%s); pass --base-path to later commands"
            record reason
        | Env_config.Not_a_workspace { path } ->
          Log.Server.warn
            "default workspace not recorded: %s holds no .masc/config; pass --base-path to later commands"
            path)
     | Workspace_root.Recorded _ -> ())
  in
  let masc_dir = Filename.concat canonical_base_path Common.masc_dirname in
  let base_path_lease =
    acquire_base_path_lock ~previous_owner
      ~lease_root:(Host_config.host ()).base_path_lease_root canonical_base_path
  in
  (* This process now holds the workspace's writer lease, so it keeps the
     facts of the stores only the lease holder writes. A process without the
     lease (the TUI, a command line tool) cannot say this and reads the files
     each time. *)
  (match Server_startup_takeover.keep_store_facts base_path_lease with
   | Server_startup_takeover.Store_facts_kept -> ()
   | Server_startup_takeover.Lease_not_held ->
     Log.Server.warn
       "store facts are read from the files each time: the BasePath lease just taken is not held");
  (* The lease has established the canonical .masc boundary. OCaml read its
     event-directory environment before entering ML, so the default needs a
     same-process exec before any thread, sampler, or scheduler.
     Reuse the deployment handoff capability rather than release ownership
     while the replacement runtime reacquires its process-lifetime handle. *)
  let event_startup =
    match Masc_runtime_events.prepare_process
        ~base_path:canonical_base_path ~executable_path ~argv:Sys.argv
        ~before_exec:(fun () ->
          Server_startup_takeover.prepare_base_path_lease_exec_handoff base_path_lease)
    with
    | result -> result
    | exception error ->
      let backtrace = Printexc.get_raw_backtrace () in
      Server_startup_takeover.release_base_path_lease base_path_lease;
      Printexc.raise_with_backtrace error backtrace
  in
  (match event_startup with
   | Ok () -> ()
   | Error error ->
     Server_startup_takeover.release_base_path_lease base_path_lease;
     Printf.eprintf "%s\n"
       (Masc_runtime_events.startup_error_to_string
          ~handoff_error_to_string:Server_startup_takeover.base_path_lock_rejection_to_string
          error);
     exit 1);
  (match prepare_identity () with
   | Ok () -> ()
   | Error (message, code) ->
     Server_startup_takeover.release_base_path_lease base_path_lease;
     Printf.eprintf "%s\n" message;
     exit code);
  (* From here on nothing depends on the directory the server was launched
     from, which may be a worktree removed while the server runs (#49545). *)
  (match Server_base_path_guard.enter canonical_base_path with
   | Ok () -> ()
   | Error message ->
     Server_startup_takeover.release_base_path_lease base_path_lease;
     Printf.eprintf "%s\n" message;
     exit 1);
  Log.init_from_env ();
  let initial_shutdown_cfg =
    match Masc.Shutdown.config_from_env_result () with
    | Ok config -> config
    | Error error ->
        Log.Server.error "[FATAL] Invalid shutdown configuration: %s"
          (Masc.Shutdown.config_error_to_string error);
        exit 1
  in
  if stripped_base_path <> ""
     && String.equal (Filename.basename stripped_base_path) Common.masc_dirname
  then
    Log.Server.warn
      "Normalizing --base-path from %s to %s because runtime base paths must point at the workspace root, not the .masc directory."
      raw_base_path canonical_base_path;
  (* The workspace [startup_root] chose, in the canonical spelling the lease
     and every path below are built from. *)
  Workspace_root.adopt workspace;
  Adopted_workspace.adopt canonical_base_path;
  (* Persist logs inside .masc/logs/ — colocated with state, not a sibling.
     Previous code wrote to base_path/logs/ which diverged from .masc/ when
     base_path differed from the repo checkout directory. *)
  let log_dir = Filename.concat masc_dir Common.logs_dirname in
  (* No Eio loop runs here, so [Fs_compat.mkdir_p] takes its [Unix] path and
     a refused mkdir is a [Unix_error]. Both failures end the boot like the
     refusals around them: one [FATAL] sentence and exit 1. Left to escape,
     the exception reaches the command line parser, which exits 125 (#51246).
     The file sink is not up, and a record emitted now would retry the
     directory that was just refused, so the sentence goes to stderr. *)
  (match Fs_compat.mkdir_p log_dir with
   | () -> ()
   | exception Unix.Unix_error (error, call, path) ->
     Printf.eprintf "[FATAL] cannot create the log directory %s: %s (%s %s)\n%!"
       log_dir (Unix.error_message error) call path;
     exit 1);
  (match Log.Ring.init_file_sink log_dir with
   | Ok () -> ()
   | Error error ->
     Printf.eprintf "[FATAL] %s\n%!" (Log.Ring.file_sink_error_to_string error);
     exit 1);
  (* Before any keeper boots, as for the console mirror below: the JSONL
     append and flush move to one OS thread, so a slow write() no longer
     stops the producing domain. They were the main thread's largest
     blocking call after #46467 (#46410). *)
  Log.Ring.start_writer ();
  Log.Ring.cleanup_old_files log_dir;
  (* The account mode is judged here, once per boot.
     The lease is held, the log sinks are up, and nothing that belongs to one
     kind of server has run. [Authz_boot_mode_read.boot] is to be called
     inside an Eio event loop (its interface), so the judgment runs in a loop
     of its own, which ends before the startup work of a single user and
     before the loop of the server. Only values leave it: no open file and
     no lock crosses to the loop of the server.

     A refusal and an exception both end the boot with a [FATAL] record and
     exit 1, as they did when the judgment ran inside the loop of the
     server. An exception left to escape from here would reach the command
     line parser, which prints it and exits 125 with no log record. The
     console mirror has not started, so the caller writes the line to the
     console before the process exits; the mirror drains nothing at exit.

     The handlers of SIGTERM and SIGINT are installed inside the loop of the
     server. A signal that arrives during the judgment or the startup work
     ends the process by the default action, as it always did during the
     startup work. *)
  let judged =
    match
      Eio_main.run (fun _env ->
        Server_runtime_bootstrap.judge ~lease:base_path_lease ~base_path:canonical_base_path)
    with
    | Ok judged -> judged
    | Error refusal ->
      Log.Server.error "[FATAL] %s" (Server_runtime_bootstrap.judge_refusal_to_string refusal);
      exit 1
    | exception exn ->
      let bt = Printexc.get_backtrace () in
      Log.Server.error "[FATAL] The account mode judgment raised: %s" (Printexc.to_string exn);
      if bt <> "" then Log.Server.error "[FATAL] Backtrace:\n%s" bt;
      exit 1
  in
  (* Decouple console mirror writes from the Eio domain before any keeper
     boots: with fd 2 on a pty, a full pty buffer (scrollback/copy-mode)
     blocks write(2) outside the scheduler and halts the whole fleet
     (#20684, 2026-06-10 live stall). It starts after the judgment so that
     the line of a refused boot is on the console when the process exits:
     of 24 refused boots measured with the mirror already running, three
     ended before the mirror wrote the line. *)
  Console_sink.start ();
  sweep_pre_keeper_state judged;
  (* Only the server samples. Sampling starts before the [Eio_main.run] of
     the server so the executor pool, which the main domain spawns while
     sampling, shares the profile and the boot-time loads of the server loop
     are in the tables. It starts after the judgment and after the startup
     work of a single user, so what those two allocate is not in the tables,
     the judged value that the server keeps included. The rate is a tenth
     of the one the OCaml manual reports as having no visible effect.
     GET /api/v1/diagnostics/memprof reads the tables. *)
  Alloc_profile.start ~sampling_rate:Alloc_profile.default_sampling_rate;
  (* Hoisted above [Eio_main.run]: the scheduler-EINTR fatal handler reads
     the pending signal after the scheduler has escaped (#43225), so the cell
     must outlive the run. The watcher fiber inside still owns consumption. *)
  let pending_shutdown_signal : Masc.Shutdown.signal option Atomic.t =
    Atomic.make None
  in
  let run_inside_scheduler env =
  Crypto_rng.ensure_default ();

  (* Enable Eio-aware locking globally (single call replaces per-module enable_eio) *)
  Eio_guard.enable ();

  (* Set global clock for Time_compat (Eio-native timestamps).
     Dashboard_cache.now() reads from Time_compat directly. *)
  Time_compat.set_clock (Eio.Stdenv.clock env);

  (* Register the clock with Dashboard_cache so every
     [get_or_compute] runs under a timeout. Without this the 37 call sites that
     do not pass a clock compute without any ceiling. *)
  Dashboard_cache.set_default_clock (Eio.Stdenv.clock env);

  (* Wire Runtime_events listener. After masc#18567 removed dead
     [Http_server_eio.start] (the only prior production caller), this
     would have been silently uninitialized. Idempotent-safe per
     [Masc_runtime_events] mli; consumed by Olly / custom callbacks
     to bracket agent turn spans ([emit_turn_start]/[emit_turn_end]). *)
  Masc_runtime_events.start_listener ();
  (match Sys.getenv_opt "MASC_WIRE_PARSE_DUMP" with
   | Some path when String.trim path <> "" ->
     Llm_provider.Complete_stream_diagnostic.set_refused_frame_sink
       (Some
          (Llm_provider.Complete_stream_diagnostic.append_refused_frame_to_path
             ~path:(String.trim path)))
   | Some _ | None -> ());
  (* Signal handlers do the minimum async-signal-safe work: mark the sticky
     global flag so any fiber that observes [Eio.Cancel.Cancelled] before the
     watcher fiber wakes up can still classify itself as a graceful drop
     ([Keeper_registry_types_failure.fiber_drop_cause]: [Graceful_shutdown]),
     then enqueue the signal name for the Eio watcher fiber to consume.
     [Atomic.set]/[Atomic.get] are lock-free and signal-safe.
     [pending_shutdown_signal] itself is bound above [Eio_main.run] so the
     scheduler-EINTR fatal handler can read it after an escape. *)
  let shutdown_watchdog : Masc.Shutdown.watchdog option Atomic.t = Atomic.make None in
  let request_shutdown signal =
    Masc.Shutdown.mark_shutting_down ();
    Runtime_codex_app_server.mark_shutting_down ();
    if Option.is_none (Atomic.get pending_shutdown_signal) then
      Atomic.set pending_shutdown_signal (Some signal)
  in
  Sys.set_signal
    Sys.sigterm
    (Sys.Signal_handle (fun _ -> request_shutdown Masc.Shutdown.Sigterm));
  Sys.set_signal
    Sys.sigint
    (Sys.Signal_handle (fun _ -> request_shutdown Masc.Shutdown.Sigint));

  let start () =
    (try
      Server_session_switch.run @@ fun ~runtime_sw sw ->
      let clock = Eio.Stdenv.clock env in
      (* The profile started above folds its event stack only when something
         drains it. This loop does, for as long as the session runs. *)
      Server_diagnostics_memprof.run_drain_loop ~sw ~clock;
      let rec await_shutdown_signal () =
        match Atomic.exchange pending_shutdown_signal None with
        | None ->
            Eio.Time.sleep clock 0.05;
            await_shutdown_signal ()
        | Some signal ->
            let shutdown_cfg =
              match Masc.Shutdown.config_from_env_result () with
              | Ok cfg -> cfg
              | Error error ->
                  Log.Server.warn
                    "[Shutdown] Invalid live shutdown configuration (%s); using startup fallback"
                    (Masc.Shutdown.config_error_to_string error);
                  initial_shutdown_cfg
            in
            let force_timeout = shutdown_cfg.force_timeout_s in
            let t_shutdown_start = Unix.gettimeofday () in
            let signal_name = Masc.Shutdown.signal_name signal in
            let log_signal =
              match signal with
              | Masc.Shutdown.Sigterm -> Log.Sigterm
              | Masc.Shutdown.Sigint -> Log.Sigint
            in
            let watchdog =
              Masc.Shutdown.start_process_deadline_watchdog_or_exit
                ~timeout_s:force_timeout
            in
            Atomic.set shutdown_watchdog (Some watchdog);
            Log.Server.info
              ~diagnostic_kind:(Log.External_signal log_signal)
              "[MASC] Received %s, shutting down gracefully (timeout=%.0fs, hard_exit=%d)..."
              signal_name force_timeout Masc.Shutdown.process_deadline_exit_code;
            (* Phase 1: Notify SSE clients *)
            let t_phase = Unix.gettimeofday () in
            let shutdown_data =
              Printf.sprintf
                {|{"jsonrpc":"2.0","method":"notifications/shutdown","params":{"reason":"%s","message":"Server is shutting down, please reconnect"}}|}
                signal_name
            in
            Sse.broadcast ~about:Sse.About.Workspace (Yojson.Safe.from_string shutdown_data);
            (* Each subscriptions/listen stream gets its cancellation and
               completion result now, while its sender can still write them;
               the delay below lets them go out before the switch is cancelled.
               A listen opened from here on gets them after its
               acknowledgement. *)
            let listens =
              Mcp_subscriptions.shut_down ~reason:("server shutdown: " ^ signal_name)
            in
            List.iter
              (fun exn ->
                Log.Server.warn "[Shutdown] subscriptions/listen closing failed: %s"
                  (Printexc.to_string exn))
              listens.Mcp_subscriptions.failed;
            Log.Server.info
              "[Shutdown] Phase 1/4 NOTIFY: sent to %d SSE clients, handed the closing to %d subscriptions/listen streams (%d refused, %d failed) (%.2fs) [active conn: %d]"
              (Sse.client_count ())
              listens.Mcp_subscriptions.closed
              listens.Mcp_subscriptions.refused
              (List.length listens.Mcp_subscriptions.failed)
              (Unix.gettimeofday () -. t_phase)
              (Server_mcp_transport_http_conn.active_session_count ());

            Eio.Time.sleep clock shutdown_cfg.notify_delay_s;
            (* Phase 2: Run shutdown hooks with cleanup timeout. Native Lane
               Add-on instances are detached alongside, under the same
               timeout, by the binary that wrote their cleanup descriptors.
               There is no room after the Board flush: the switch cancel that
               follows takes seconds more before the process deadline is
               disarmed. A detach the timeout cuts short leaves its binding
               for the next server. *)
            let t_phase = Unix.gettimeofday () in
            Log.Server.info "[Shutdown] Phase 2/4 HOOKS: starting (timeout=%.1fs)"
              shutdown_cfg.cleanup_timeout_s;
            Eio.Fiber.both
              (fun () ->
                try
                  Eio.Time.with_timeout_exn clock shutdown_cfg.cleanup_timeout_s
                    (fun () -> Masc.Shutdown_hooks.run_all ())
                with
                | Eio.Time.Timeout ->
                    Log.Server.warn
                      "[Shutdown] Phase 2/4 HOOKS: timeout after %.1fs, proceeding (total=%.1fs)"
                      shutdown_cfg.cleanup_timeout_s
                      (Unix.gettimeofday () -. t_shutdown_start)
                | Eio.Cancel.Cancelled _ as e -> raise e
                | exn ->
                    Log.Server.warn
                      "[Shutdown] Phase 2/4 HOOKS: failed after %.2fs: %s"
                      (Unix.gettimeofday () -. t_phase)
                      (Printexc.to_string exn))
              (fun () ->
                try
                  Eio.Time.with_timeout_exn clock shutdown_cfg.cleanup_timeout_s
                    Masc.Shutdown_hooks.run_lane_addon_shutdown;
                  Log.Server.info "[Shutdown] Phase 2/4 LANE: done (%.2fs)"
                    (Unix.gettimeofday () -. t_phase)
                with
                | Eio.Time.Timeout ->
                    Log.Server.warn
                      "[Shutdown] Phase 2/4 LANE: timeout after %.1fs; the next server recovers what is left (total=%.1fs)"
                      shutdown_cfg.cleanup_timeout_s
                      (Unix.gettimeofday () -. t_shutdown_start)
                | Eio.Cancel.Cancelled _ as e -> raise e
                | exn ->
                    Log.Server.warn
                      "[Shutdown] Phase 2/4 LANE: failed after %.2fs: %s"
                      (Unix.gettimeofday () -. t_phase)
                      (Printexc.to_string exn));
            let now = Unix.gettimeofday () in
            Log.Server.info "[Shutdown] Phase 2/4 HOOKS: done (%.2fs, total=%.1fs) [active conn: %d]"
              (now -. t_phase)
              (now -. t_shutdown_start)
              (Server_mcp_transport_http_conn.active_session_count ());
            (* Phase 3: Board flush with 2s timeout *)
            let t_phase = Unix.gettimeofday () in
            Log.Server.info "[Shutdown] Phase 3/4 BOARD: flush starting (timeout=2.0s)";
            (try
              Eio.Time.with_timeout_exn clock 2.0
                (fun () -> Board_dispatch.flush ())
            with
            | Eio.Time.Timeout ->
                Log.Server.warn
                  "[Shutdown] Phase 3/4 BOARD: timeout after 2.0s (total=%.1fs)"
                  (Unix.gettimeofday () -. t_shutdown_start)
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
                Log.Server.warn
                  "[Shutdown] Phase 3/4 BOARD: skipped after %.2fs: %s"
                  (Unix.gettimeofday () -. t_phase)
                  (Printexc.to_string exn));
            let now = Unix.gettimeofday () in
            Log.Server.info "[Shutdown] Phase 3/4 BOARD: done (%.2fs, total=%.1fs) [active conn: %d]"
              (now -. t_phase)
              (now -. t_shutdown_start)
              (Server_mcp_transport_http_conn.active_session_count ());

            (* Phase 4: Return normally — Eio.Fiber.first will cancel
               run_server cleanly via Eio.Cancel.Cancelled. *)
            Log.Server.info
              "[Shutdown] Phase 4/4 CANCEL: server cancel (total=%.1fs) [active conn: %d]"
              (Unix.gettimeofday () -. t_shutdown_start)
              (Server_mcp_transport_http_conn.active_session_count ());
            ()
            in
            Eio.Fiber.first
            (fun () ->
              run_server
                ~sw
                ~runtime_sw
                ~env
                ~address:bind_address
                ~port
                ~judged
                ~input_base_path:raw_base_path
                ~on_ready
                ~accept_store_quarantine)
            await_shutdown_signal;
            (* Server stopped; close SSE connections after server is down. *)
            (try Server_mcp_transport_http_conn.close_all_sse_connections ()
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
                Log.Server.warn "shutdown: SSE close error: %s"
                  (Printexc.to_string exn));
            Log.Server.info "MASC MCP: Server stopped, waiting for background fibers... [active conn: %d]"
            (Server_mcp_transport_http_conn.active_session_count ());
            (* Failing the switch cancels all remaining background fibers.
               Returning normally would leave non-daemon background loops
               running and make [Eio.Switch.run] wait forever. *)
            raise Graceful_shutdown

    with
    | Graceful_shutdown ->
        Log.Server.info "MASC MCP: Background fibers finished, shutdown complete."
    | Eio.Cancel.Cancelled _ ->
        Log.Server.info "MASC MCP: Server cancelled, waiting for background fibers..."
    | exn
      when Masc.Shutdown.is_benign_termination
             ~benign:(function
               | Graceful_shutdown | Eio.Cancel.Cancelled _ -> true
               | _ -> false)
             exn ->
        (* Failing the switch to end shutdown cancels in-flight fibers; a
           cancellable finalizer then raises [Cancelled] wrapped as
           [Fun.Finally_raised], which Eio combines with [Graceful_shutdown]
           into one [Eio.Exn.Multiple].  [is_benign_termination] unwraps that
           wrapper structure and classifies the leaves, so the combined value
           is recognised as a clean shutdown rather than falling through to the
           [FATAL] handler below and exiting 1 on every restart (#25118). The
           caller-side [benign] classifies only leaf exceptions. *)
        Log.Server.info
          "MASC MCP: Background fibers finished, shutdown complete (with benign in-flight cancellations)."
    | Unix.Unix_error (Unix.EADDRINUSE, _, _) ->
        Log.Server.error "[FATAL] Listener bind refused: port=%d errno=EADDRINUSE (%s)"
          port (Unix.error_message Unix.EADDRINUSE);
        exit 1
    | Unix.Unix_error (Unix.EACCES, _, _) ->
        Log.Server.error "[FATAL] Permission denied binding to port %d" port;
        exit 1
    | Out_of_memory ->
        Printf.eprintf "[FATAL] Out_of_memory\n%!";
        exit 1
    | Stack_overflow ->
        Printf.eprintf "[FATAL] Stack_overflow\n%!";
        exit 1
    | exn ->
        let bt = Printexc.get_backtrace () in
        Log.Server.error "[FATAL] Unhandled exception: %s" (Printexc.to_string exn);
        if bt <> "" then Log.Server.error "[FATAL] Backtrace:\n%s" bt;
        exit 1)
  in
  start ();
  (match Atomic.get shutdown_watchdog with
   | None -> ()
   | Some watchdog ->
       (match Masc.Shutdown.disarm_deadline_watchdog watchdog with
        | Masc.Shutdown.Disarmed | Masc.Shutdown.Already_disarmed -> ()
        | Masc.Shutdown.Already_fired ->
            Masc.Shutdown.await_deadline_watchdog watchdog));
  Log.Server.info "MASC MCP: Shutdown complete."
  in
  (* [Eio_posix.Sched.clear_event_fd] in the locked eio 1.3 lets EINTR escape
     the scheduler loop, killing the server (#43225). The loop state is
     unrecoverable from the outside, so record the signal and process state,
     then exit. Only EINTR is caught here; anything else keeps its existing
     path to the toplevel. Every sampled field is scheduler-independent
     (atomics, a try-lock counter, module-init constants). *)
  let run_observed env =
    match schema_observation with
    | None -> run_inside_scheduler env
    | Some (mode, directory) ->
      (* Runtime-events setup above can exec this same argv before starting
         the scheduler. Own the output only after that handoff, and install
         the finalizer only after exclusive creation succeeds. *)
      Unix.mkdir directory 0o700;
      let observer = Schema_observation.create ~mode in
      let write_report () =
          (* All server-owned switches and pool jobs have settled. The
             observer binding is gone before snapshot serialization and I/O. *)
          let report = Schema_observation.snapshot observer in
          match Fs_compat.write_file_atomic_strict_staged
                  (Filename.concat directory "report.json")
                  ~write:(fun channel ->
                    Schema_observation.write_report_json
                      ~write:(output_string channel) report) with
          | Ok () -> ()
          | Error failure ->
            Printexc.raise_with_backtrace failure.exception_ failure.backtrace
      in
      match Schema_observation.within observer
              (fun () -> run_inside_scheduler env) with
      | result ->
          (* Keep report-only failures on the existing finalizer path. In
             particular, report I/O EINTR is not a scheduler-loop EINTR. *)
          Fun.protect (fun () -> result) ~finally:write_report
      | exception primary ->
          let primary_backtrace = Printexc.get_raw_backtrace () in
          (match write_report () with
           | () -> Printexc.raise_with_backtrace primary primary_backtrace
           | exception report_error ->
               let report_backtrace = Printexc.get_raw_backtrace () in
               let primary_failure = primary, primary_backtrace in
               let report_failure = report_error, report_backtrace in
               let log_other (error, backtrace) =
                 Eio.traceln "schema-observe: additional failure: %s\n%s"
                   (Printexc.to_string error)
                   (Printexc.raw_backtrace_to_string backtrace)
               in
               let preserve_reserved (error, backtrace) other =
                 match Agent_core.Llm_provider.Reserved_exn.reraise_if_reserved error with
                 | () -> ()
                 | exception reserved ->
                     log_other other;
                     Printexc.raise_with_backtrace reserved backtrace
               in
               (* A primary control exception wins over any report failure.
                  [combine] would discard bare cancellation; wrapping EINTR
                  would bypass the typed scheduler diagnostic below. *)
               preserve_reserved primary_failure report_failure;
               match primary with
               | Unix.Unix_error (error, _, _) when error = Unix.EINTR ->
                   log_other report_failure;
                   Printexc.raise_with_backtrace primary primary_backtrace
               | other_primary ->
                   preserve_reserved report_failure primary_failure;
                   let combined, backtrace =
                     Eio.Exn.combine primary_failure report_failure
                   in
                   Printexc.raise_with_backtrace combined backtrace)
  in
  (match Eio_main.run run_observed with
   | () -> ()
   | exception Unix.Unix_error (Unix.EINTR, func, _) ->
     let ctx : Masc.Server_scheduler_eintr.context =
       {
         Masc.Server_scheduler_eintr.pending_shutdown =
           Atomic.get pending_shutdown_signal;
         uptime_s = Masc.Server_startup_state.elapsed_since_start ();
         mcp_sessions = Server_mcp_transport_http_conn.active_session_count ();
         ocaml_version = Sys.ocaml_version;
         masc_version = Build_version.current;
         git_commit = Build_identity.embedded_commit;
         pid = Unix.getpid ();
       }
     in
     Log.Server.error
       "%s"
       (Masc.Server_scheduler_eintr.describe
          ctx
          ~syscall:func
          ~backtrace:(Printexc.get_backtrace ()));
     exit 1)

(* The identity a serving process reports and the dashboard it installs. *)
let initialize_served_identity () =
  let identity = Build_identity.current () in
  Installed_dashboard.initialize ~executable_path:identity.executable_path
    ~binary_commit:identity.binary_commit

let long_flag name = "--" ^ name

(* RFC-0470 §4.2 (#38700). A server that holds the terminal it was started
   from stops whole once any of its children reads that terminal from the
   background. So a start that has a terminal does not serve: it starts the
   server in a session of its own and stays on the terminal, showing the
   server's output and passing ^C and hangup on as SIGTERM. The workspace is
   resolved here only to name it to the server, which takes it itself. *)
let supervise_from_terminal ~host ~port ~base_path ~accept_store_quarantine
      ~record_default ~previous_owner ~provenance_flags =
  let workspace =
    Server_base_path_guard.exit_on_no_workspace
      (Server_base_path_guard.startup_root ~cli_base_path:base_path)
  in
  (* The server reads the root as --base-path, a flag. A root found from the
     record was not written to the record again, so it still is not. *)
  let record_default_flags =
    match record_default, workspace.Workspace_root.source with
    | true, (Workspace_root.Flag | Workspace_root.Current_directory) ->
      [ long_flag record_default_flag ]
    | true, Workspace_root.Recorded _
    | false, (Workspace_root.Flag | Workspace_root.Current_directory
             | Workspace_root.Recorded _) -> []
  in
  let flags =
    (match previous_owner with
     | Wait_for_previous_owner -> [ long_flag wait_for_previous_owner_flag ]
     | Refuse_previous_owner -> [])
    @ (if accept_store_quarantine then [ long_flag accept_store_quarantine_flag ] else [])
    @ record_default_flags
    @ provenance_flags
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

let run_cmd_exit host port base_path accept_store_quarantine provenance_path provenance_sha256 provenance_device provenance_inode record_default previous_owner =
  let serve ~bind_provenance =
    let prepare_identity () =
      initialize_served_identity ();
      bind_provenance ()
    in
    run_cmd ~record_default ~previous_owner ~prepare_identity
      ~executable_path:Build_identity.resolved_executable_path
      host port base_path accept_store_quarantine;
    Cmd.Exit.ok
  in
  (* Decided before the workspace lease and the Eio runtime: only the server
     takes either. *)
  let serve_or_supervise ~provenance_flags ~bind_provenance =
    match Masc_server_lifecycle.controlling_terminal () with
    | Masc_server_lifecycle.No_controlling_terminal -> serve ~bind_provenance
    | Masc_server_lifecycle.Controlling_terminal ->
      supervise_from_terminal ~host ~port ~base_path ~accept_store_quarantine
        ~record_default ~previous_owner ~provenance_flags
  in
  match provenance_path, provenance_sha256, provenance_device, provenance_inode with
  | None, None, None, None -> serve_or_supervise ~provenance_flags:[] ~bind_provenance:(fun () -> Ok ())
  | Some path, Some sha256, Some device, Some inode ->
    serve_or_supervise
      ~provenance_flags:
        [ long_flag build_provenance_path_flag; path
        ; long_flag build_provenance_sha256_flag; sha256
        ; long_flag build_provenance_device_flag; string_of_int device
        ; long_flag build_provenance_inode_flag; string_of_int inode ]
      ~bind_provenance:(fun () ->
      Build_identity.bind_executable_provenance ~path ~sha256 ~device ~inode
      |> Result.map_error (fun message ->
        (Printf.sprintf "invalid build provenance: %s" message, Cmd.Exit.some_error)))
  | _ ->
    Printf.eprintf
      "all build provenance path, SHA-256, device, and inode fields must be provided together\n";
    Cmd.Exit.cli_error

let auth_cmd =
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
           ^ Masc_cli_auth.account_server_line
           ^ ".")
      ]
    in
    Cmd.v
      (Cmd.info "bootstrap" ~doc ~man)
      Term.(
        const (fun base_path external_store ->
          Masc_cli_auth.bootstrap
            ~base_path:(Env_config.normalize_masc_base_path_input base_path)
            ~external_store)
        $ base_path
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
          Masc_cli_auth.invite ~base_path:(Env_config.normalize_masc_base_path_input base_path))
        $ base_path)
  in
  let preflight_operator_keepers_cmd =
    let doc =
      "Validate existing Keeper definitions before a multi-account migration. Stop the server first."
    in
    Cmd.v
      (Cmd.info "preflight-operator-keepers" ~doc)
      Term.(
        const (fun base_path ->
          Masc_cli_auth.preflight_operator_keepers
            ~base_path:(Env_config.normalize_masc_base_path_input base_path))
        $ base_path)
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
          Masc_cli_auth.register_operator_keepers
            ~base_path:(Env_config.normalize_masc_base_path_input base_path)
            ~names)
        $ base_path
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
           ^ Masc_cli_auth.github_client_secret_env
           ^ ".")
      ]
    in
    let port =
      let doc = "The port on 127.0.0.1." in
      Arg.(value & opt int Masc_cli_auth.default_preview_port & info [ "port" ] ~docv:"PORT" ~doc)
    in
    let github_client_id =
      let doc = "The client ID of the GitHub OAuth App." in
      Arg.(required & opt (some string) None & info [ "github-client-id" ] ~docv:"ID" ~doc)
    in
    Cmd.v
      (Cmd.info "preview" ~doc ~man)
      Term.(
        const (fun base_path port github_client_id ->
          Masc_cli_auth.preview
            ~select_dashboard:initialize_served_identity
            ~base_path:(Env_config.normalize_masc_base_path_input base_path)
            ~port
            ~github_client_id)
        $ base_path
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
    let normalized base_path = Env_config.normalize_masc_base_path_input base_path in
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
            Masc_cli_auth.service_credential_issue ~base_path:(normalized base_path) ~service)
          $ base_path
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
            Masc_cli_auth.service_credential_revoke ~base_path:(normalized base_path) ~credential)
          $ base_path
          $ credential)
    in
    let list_cmd =
      let doc = "List the Service credentials with their service and status, with no secret." in
      Cmd.v
        (Cmd.info "list" ~doc ~man:[ `S Manpage.s_description; lease_note ])
        Term.(
          const (fun base_path ->
            Masc_cli_auth.service_credential_list ~base_path:(normalized base_path))
          $ base_path)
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

let login_cmd =
  let doc =
    "Verify or exchange the host-local Multi-Account operator session \
     (.masc/auth/local-operator.session) against this workspace, or \
     auto-bootstrap a fresh workspace offline, and print dashboard / accounts \
     / MCP URLs without exposing secret bytes."
  in
  let info = Cmd.info "login" ~doc in
  let run base_path port as_json = Masc_cli_login.login ~base_path ~port ~as_json in
  Cmd.v info Term.(const run $ base_path $ port $ login_json)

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
    Masc_cli_login.mcp_config
      ~base_path ~host ~port ~client_env ~expiring ~expiry_hours ~client
  in
  Cmd.v info
    Term.(
      const run $ base_path $ host $ port $ mcp_config_client_env
      $ mcp_config_expiring $ mcp_config_expiry_hours $ mcp_config_client)

(* `masc` with no subcommand is the product's front door, and the front door is
   the terminal: the TUI is where Keepers are watched and steered, and it starts
   this same binary as its server when nothing answers the port. So an
   interactive bare invocation hands over to [masc-tui] instead of serving.

   Every condition has to hold, because the same bare invocation is how service
   managers and containers start the server:

   - a terminal on both stdin and stdout — a pipe, a unit file or a CI step has
     neither;
   - the default loopback host — `--host 0.0.0.0` is a deployment asking for a
     server, and the TUI carries no --host to hand it;
   - no server-deployment flag — build provenance is passed by the deploy
     path, and the store-quarantine override by an operator who accepts it
     or by `masc restart` for one; each asks for a server;
   - a `masc-tui` beside this binary or on PATH — the layout install.sh creates.
     A source checkout builds `masc_tui.exe` under a different name and the
     container image ships no TUI at all, so both keep the server they had.

   `masc start` always starts a server, whatever the terminal looks like; on
   a terminal it stays as that server's supervisor (RFC-0470 §4.2). The rule itself
   lives in [Masc_front_door] so it runs under a test without a TTY; what stays
   here is the effects it reads and the handover it performs. *)
let stdio_is_a_terminal () =
  match Unix.isatty Unix.stdin && Unix.isatty Unix.stdout with
  | answer -> answer
  | exception Unix.Unix_error _ -> false

let path_is_executable candidate =
  match Unix.access candidate [ Unix.X_OK ] with
  | () -> true
  | exception Unix.Unix_error _ -> false

let front_door_cmd_exit
      host requested_port base_path accept_store_quarantine
      provenance_path provenance_sha256 provenance_device provenance_inode
      record_default =
  let serve () =
    match
      resolve_connection_port base_path requested_port,
      Server_bootstrap_http.resolve_host ~flag:host ~base_path:(selected_base_path base_path)
    with
    | Error error, (Ok _ | Error _) ->
      prerr_endline (Workspace_connection.error_message error);
      1
    | Ok _, Error message ->
      prerr_endline message;
      1
    | Ok port, Ok host ->
      run_cmd_exit host (Workspace_connection.to_int port) base_path accept_store_quarantine provenance_path
        provenance_sha256 provenance_device provenance_inode record_default
        Refuse_previous_owner
  in
  let deployment_flags_present =
    record_default
    || accept_store_quarantine
    || Option.is_some provenance_path
    || Option.is_some provenance_sha256
    || Option.is_some provenance_device
    || Option.is_some provenance_inode
  in
  (* Routing only constructs an unused TUI argv. Resolve the workspace's saved
     endpoint only after the interactive journey has chosen its workspace: an
     explicit --host is compared with MASC_HOST or the address this build
     ships, and the workspace's runtime.toml is not read here. *)
  let default_host = Env_config.Transport.host () in
  match Workspace_connection.resolve ~base_path:None ~cli:requested_port
          ~environment:(Env_config_core.raw_value_opt Env_config_core.http_port_env_key) with
  | Error error -> prerr_endline (Workspace_connection.error_message error); 1
  | Ok routing_port ->
  match
    Masc_front_door.decide
      ~interactive:(stdio_is_a_terminal ())
      ~host:(Option.value host ~default:default_host)
      ~default_host
      ~deployment_flags_present
      ~port:(Workspace_connection.to_int routing_port)
      ~base_path
      ~executable_name:Sys.executable_name
      ~path_env:(Sys.getenv_opt "PATH")
      ~is_executable:path_is_executable
  with
  | Masc_front_door.Serve -> serve ()
  | Masc_front_door.Open_tui _ ->
    Masc_cli_onboarding.run ~base_path ~port:requested_port ~resume:true ~sandbox_step:false

let start_cmd =
  let doc =
    "Start the MASC MCP server (HTTP/SSE). What `masc` with no subcommand does \
     everywhere except an interactive terminal, where the bare name opens the \
     fleet TUI instead. Use this name whenever the server is what you want. \
     Run from a terminal, it starts the server without that terminal and stays \
     to show its output; Ctrl-C or closing the terminal stops the server."
  in
  let info = Cmd.info "start" ~doc in
  Cmd.v info
    Term.(const run_cmd_exit $ host $ port $ run_base_path $ accept_store_quarantine $ build_provenance_path $ build_provenance_sha256 $ build_provenance_device $ build_provenance_inode $ record_default_arg $ previous_owner_arg)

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
    run_cmd ~schema_observation:(mode, directory)
      ~prepare_identity:(fun () -> initialize_served_identity (); Ok ())
      ~executable_path:Build_identity.resolved_executable_path
      host port (Some workspace) false;
    Cmd.Exit.ok
  in
  Cmd.v (Cmd.info "schema-observe"
    ~doc:"Run an owned server experiment and record actual schema work until shutdown.")
    Term.(const run $ mode $ directory $ host $ port $ run_base_path)

let runtime_config_path_for_base_path base_path =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
  let config_root =
    Config_dir_resolver.base_path_config_root
      ~cwd:(Config_dir_resolver.current_working_dir ())
      base_path
  in
  Filename.concat config_root Config_dir_resolver.runtime_toml_filename

let runtime_default_id =
  let doc = "Concrete runtime id to write into [runtime].default" in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"RUNTIME_ID" ~doc)

let runtime_default_set_cmd_exit base_path port runtime_id setup_lanes fallback_runtime_ids bind_imp =
  let fail msg = Printf.eprintf "runtime-default-set failed: %s\n" msg; 1 in
  let runtime_config_path = runtime_config_path_for_base_path base_path in
  match
    if setup_lanes then Ok ()
    else if bind_imp then Error "--setup-imp requires --setup-lanes"
    else if fallback_runtime_ids <> [] then Error "--fallback-runtime requires --setup-lanes"
    else Ok ()
  with
  | Error msg -> fail msg
  | Ok () ->
  (* Validate against the same catalog sources as server startup, before the
     config writer checks deployment-local provider/model bindings. This
     command edits the resolved runtime file, so its sibling overlay must come
     from that same config root. No server services are started. *)
  match Runtime_model_catalog_boot.configure_agent_core_model_catalog_env () with
  | exception Env_config_core.Config_error message -> fail message
  | (_ : string option) ->
  (* With no process holding the workspace lease, the command writes the file
     itself: then nothing else writes it and no reader is waiting to be told. *)
  let write_locally () =
    let result =
      try
        if setup_lanes then
          Runtime.set_first_run_runtime ~runtime_config_path ~fallback_runtime_ids ~bind_imp ~runtime_id ()
        else Runtime.set_runtime_default ~runtime_config_path ~runtime_id ()
      with Env_config_core.Config_error message -> Error message
    in
    match result with
    | Ok _receipt ->
        Printf.printf "set [runtime].default = \"%s\" in %s\n" runtime_id
          runtime_config_path;
        0
    | Error msg -> fail msg
  in
  match Unix.realpath base_path with
  | exception Unix.Unix_error _ -> write_locally ()
  | real_base_path ->
    let route =
      Masc_cli_runtime_config_remote.with_client (fun ~clock ->
        match
          Masc_cli_runtime_config_remote.find ~clock ~base_path:real_base_path ~port
        with
        | Error message -> `Refused message
        | Ok Masc_cli_runtime_config_remote.No_server -> `Local
        | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
          (* RFC-0482 §3.2: the running server is the writer. The edit is the
             one the local write commits, made to the text the server holds;
             the server validates the whole file again when it saves. *)
          let edit text =
            try
              if setup_lanes then
                Runtime.first_run_runtime_text ~fallback_runtime_ids ~bind_imp ~runtime_id text
              else Runtime.runtime_default_text ~runtime_id text
            with Env_config_core.Config_error message -> Error message
          in
          `Through_server (Masc_cli_runtime_config_remote.save ~clock server ~edit))
    in
    (match route with
     | `Refused message -> fail message
     | `Local -> write_locally ()
     | `Through_server (Error message) -> fail message
     | `Through_server (Ok Masc_cli_runtime_config_remote.Unchanged) ->
         Printf.printf "[runtime].default is already \"%s\" in the running server's runtime.toml\n"
           runtime_id;
         0
     | `Through_server (Ok (Masc_cli_runtime_config_remote.Saved { path })) ->
         Printf.printf "set [runtime].default = \"%s\" in %s through the running server\n"
           runtime_id path;
         0)

let runtime_default_set_cmd =
  let doc =
    "Validate and update [runtime].default in runtime.toml using the runtime \
     config writer. While a server holds this workspace and announces the \
     port, the edit is saved through that server; with nothing holding the \
     workspace the command writes the file; any other holder stops it."
  in
  let info = Cmd.info "runtime-default-set" ~doc in
  let setup_lanes = Arg.(value & flag & info ["setup-lanes"]
    ~doc:"Use this primary runtime for the default and internal model lanes; persist selected fallbacks in its declared lane.") in
  let fallback_runtime_ids = Arg.(value & opt_all string [] & info ["fallback-runtime"]
    ~docv:"RUNTIME_ID" ~doc:"Append an enabled runtime to the primary lane in option order. Requires --setup-lanes; internal exact-output lanes stay primary-only.") in
  let bind_imp = Arg.(value & flag & info ["setup-imp"]
    ~doc:"Explicitly select this primary lane for imp, preserving other Keeper assignments. Requires --setup-lanes.") in
  Cmd.v info Term.(const runtime_default_set_cmd_exit $ base_path $ port $ runtime_default_id $ setup_lanes $ fallback_runtime_ids $ bind_imp)

let runtime_wizard_field ~field value =
  if String.exists (Char.equal '\000') value
  then Error (Printf.sprintf "runtime-wizard-catalog field %s contains a NUL byte" field)
  else Ok value

let runtime_wizard_fields fields =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (field, value) :: rest ->
        (match runtime_wizard_field ~field value with
         | Error _ as err -> err
         | Ok value -> loop (value :: acc) rest)
  in
  loop [] fields

let runtime_wizard_credential_key (provider : Runtime_schema.provider) =
  match provider.credentials with
  | None -> Ok ""
  | Some (Runtime_schema.Env key) -> Ok key
  | Some (Runtime_schema.File _ | Runtime_schema.Inline _) ->
      Error
        (Printf.sprintf
           "provider %s uses a non-env credential; the setup wizard reports only \
            environment-variable keys"
           provider.id)

let runtime_wizard_binding_for_provider = Runtime_wizard_inventory.binding_for_provider

let runtime_wizard_provider_record cfg (provider : Runtime_schema.provider) =
  match provider.transport with
  | Runtime_schema.Cli command ->
      (* A subscription runtime is reached through its own CLI (Claude Code /
         Codex / Antigravity), not an HTTP endpoint and not an .env key: the
         wizard offers it as a subscription and lets that CLI own the login.
         [command] is the binary the installer probes for with `command -v`;
         whether that CLI is actually signed in is a later, probe-based step. *)
      (match runtime_wizard_binding_for_provider cfg provider with
       | Error _ as err -> err
       | Ok binding ->
           runtime_wizard_fields
             [ "kind", "subscription"
             ; "id", provider.id
             ; "display_name", provider.display_name
             ; "command", command
             ; "runtime_id", Runtime_schema.binding_key binding
             ])
  | Runtime_schema.Http endpoint ->
      (match
         ( runtime_wizard_credential_key provider
         , runtime_wizard_binding_for_provider cfg provider )
       with
       | Error msg, _ | _, Error msg -> Error msg
       | Ok credential_key, Ok binding ->
           let runtime_id = Runtime_schema.binding_key binding in
           runtime_wizard_fields
             [ "kind", "provider"
             ; "id", provider.id
             ; "display_name", provider.display_name
             ; "credential_key", credential_key
             ; "endpoint", endpoint
             ; ( "healthcheck_url"
               , match provider.healthcheck with
                 | None -> ""
                 | Some healthcheck ->
                     Runtime_schema.healthcheck_probe_url healthcheck ~endpoint )
             ; "runtime_id", runtime_id
             ])

let runtime_wizard_default_record (cfg : Runtime_schema.config) =
  match cfg.default_runtime_id with
  | None -> Ok None
  | Some runtime_id ->
      (match
         List.find_opt
           (fun (binding : Runtime_schema.binding) ->
              String.equal (Runtime_schema.binding_key binding) runtime_id)
           cfg.bindings
       with
       | Some binding ->
           (match
              runtime_wizard_fields
                [ "kind", "default-provider"; "id", binding.provider_id ]
            with
            | Error _ as err -> err
            | Ok record -> Ok (Some record))
       | None ->
           (match
              runtime_wizard_fields
                [ "kind", "default-runtime-missing"; "runtime_id", runtime_id ]
            with
            | Error _ as err -> err
            | Ok record -> Ok (Some record)))

let runtime_wizard_catalog_records (cfg : Runtime_schema.config) =
  (* One provider the wizard cannot represent -- a CLI-transport runtime with no
     endpoint, or ambiguous bindings it will not guess -- is skipped with a
     warning rather than failing the whole catalog. The wizard offers what it
     can and stays silent about what it cannot, so a single misconfigured or
     out-of-scope provider does not deny every other one. *)
  let rec provider_records acc = function
    | [] -> List.rev acc
    | provider :: rest ->
        (match runtime_wizard_provider_record cfg provider with
         | Error msg ->
             Printf.eprintf "runtime-wizard-catalog: skipping provider %s: %s\n"
               provider.id msg;
             provider_records acc rest
         | Ok record -> provider_records (record :: acc) rest)
  in
  let enabled_providers =
    List.filter (fun (provider : Runtime_schema.provider) -> provider.enabled) cfg.providers
  in
  match provider_records [] enabled_providers with
  | [] ->
      Error
        "runtime.toml has no provider the setup wizard can offer (every enabled \
         provider was CLI-transport, credential-less, or had ambiguous bindings)"
  | records ->
      (match runtime_wizard_default_record cfg with
       | Error _ as err -> err
       | Ok None -> Ok records
       | Ok (Some default_record) -> Ok (records @ [ default_record ]))

let runtime_wizard_print_record fields =
  List.iter
    (fun field ->
       output_string stdout field;
       output_char stdout '\000')
    fields

let runtime_wizard_parse_errors errors =
  errors
  |> List.map (fun (err : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" err.path err.message)
  |> String.concat "; "

let runtime_wizard_catalog_cmd_exit base_path json private_credentials =
  let runtime_config_path = runtime_config_path_for_base_path base_path in
  match Runtime_toml.parse_file runtime_config_path with
  | Error errors ->
      Printf.eprintf "runtime-wizard-catalog failed: %s\n"
        (runtime_wizard_parse_errors errors);
      1
  | Ok cfg when json ->
      print_endline (Yojson.Safe.to_string (Runtime_wizard_inventory.to_json
        ~include_credential_references:private_credentials cfg)); 0
  | Ok cfg ->
      (match runtime_wizard_catalog_records cfg with
       | Error msg ->
           Printf.eprintf "runtime-wizard-catalog failed: %s\n" msg;
           1
       | Ok records ->
           List.iter runtime_wizard_print_record records;
           0)

let runtime_wizard_catalog_cmd =
  let doc =
    "Print the typed provider catalog used by the first-run install wizard."
  in
  let info = Cmd.info "runtime-wizard-catalog" ~doc in
  let json = Arg.(value & flag & info [ "json" ] ~doc:"Print every enabled provider/model binding as JSON.") in
  let private_credentials = Arg.(value & flag & info ["private-credentials"]
    ~doc:"Local setup only: include protected credential file references in JSON, never their values.") in
  Cmd.v info Term.(const runtime_wizard_catalog_cmd_exit $ base_path $ json $ private_credentials)

(* A subscription runtime signs in through its own CLI. This asks whether it is
   signed in *right now*, reusing the same login checks the server's official-
   client probe uses -- [Runtime_claude_code.probe_subscription] /
   [Runtime_codex_app_server.probe_subscription], which measure the login
   without submitting a model turn. The install wizard calls this to upgrade a
   subscription from "installed" (command -v) to "signed in". A CLI probe has no
   drift-safe shell equivalent, which is why it lives here rather than in
   install.sh.

   Output contract (stdout first word, then exit code) so a shell caller can
   read either: authenticated (0) / not-authenticated (1) / not-a-subscription
   (2, an HTTP provider) / unsupported (3, an ACP host has no login probe) /
   the runtime id is not configured (4) / account-not-authorized (5, the
   account access of the workspace refused the probe). *)
let runtime_probe_subscription_timeout_s = 20.0

let runtime_verification_timeout_s = 120.0

(* A host tool starts a client on an account only as the
   single user of a base path never set up for accounts (plan D2-2, D2-3).
   Every command that verifies a runtime publishes that access here, once,
   before the verification: runtime-verify and the model check of setup
   alike. On a base path set up for accounts the judgment refuses, so an
   operator call stays closed there (plan D2-4). The error is the reasons of
   the judgment. *)
let verify_runtime_execution ~base_path runtime timeout_s =
  match
    Runtime_account_access.publish_host_tool ~base_path
      ~config_dir:(Env_config_core.masc_config_dir_opt ())
  with
  | Error (first, rest) -> Error (first :: rest)
  | Ok () ->
    (* The challenge is the managed prompt [runtime_verification.challenge]
       (#57682), and the registry is filled only by a boot. A CLI does not
       own the runtime prompt directory, so it loads the prompts the way the
       probes do: this binary's embedded prompts unpacked into a private
       directory, then the overrides saved under [base_path]. A prompt still
       missing after that stays an Unavailable invalid_configuration. *)
    Server_runtime_bootstrap.bootstrap_prompt_registry_from_binary ~base_path;
    Ok (Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      (* macOS TMPDIR sits under the /var -> /private/var symlink, and an
         Antigravity runtime root must be its own realpath. *)
      let private_path = Filename.temp_dir "masc-runtime-verify-" "" |> Unix.realpath in
      Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_path);
      (* The env and clock a provider request reads are installed inside; the
         verification's own bound is the command's [timeout_s]. *)
      Runtime_verification.verify_as_command ~env ~sw ~private_dir:private_path ~timeout_s
        ~account_request:Runtime_account_access.Operator_call runtime)))

let account_access_refused = "A host tool does not start a client on an account of this base path."

let runtime_verify_cmd_exit base_path runtime_id timeout_s =
  let unavailable ?detail code message =
    print_endline
      (Yojson.Safe.to_string
         (Runtime_verification.unavailable_to_json ?detail ~runtime_id ~code ~message ()));
    2
  in
  if not (Float.is_finite timeout_s) || timeout_s <= 0. then
    unavailable "invalid_timeout" "Verification timeout must be finite and positive."
  else
    let config_path = runtime_config_path_for_base_path base_path in
    let loaded = Runtime_model_catalog_boot.load_standalone_list ~config_path in
    match loaded with
    | Error message ->
      unavailable
        ~detail:message
        "invalid_configuration"
        "The workspace runtime configuration could not be loaded."
    | Ok (runtimes, _, _, _, _) ->
      match List.find_opt (fun (runtime : Runtime_instance.t) -> runtime.id = runtime_id) runtimes with
      | None -> unavailable "runtime_not_configured" "The requested runtime is not an enabled configured binding."
      | Some runtime ->
        (try
          match verify_runtime_execution ~base_path runtime timeout_s with
          | Error reasons ->
            unavailable ~detail:(String.concat "; " reasons) "account_access_refused"
              account_access_refused
          | Ok result ->
            print_endline (Yojson.Safe.to_string (Runtime_verification.to_json result));
            Runtime_verification.exit_code result
         with Eio.Io _ | Unix.Unix_error _ | Sys_error _ ->
           unavailable "verification_session_failed" "The isolated verification session could not start or finish.")

let runtime_verify_cmd =
  let runtime_id = Arg.(required & pos 0 (some string) None & info [] ~docv:"RUNTIME_ID") in
  let timeout = Arg.(value & opt float runtime_verification_timeout_s & info ["timeout"] ~docv:"SECONDS"
    ~doc:"Deadline for cancellable client admission and model/tool exchange.") in
  Cmd.v (Cmd.info "runtime-verify" ~doc:"Verify the selected model response and a harmless tool-result roundtrip.")
    Term.(const runtime_verify_cmd_exit $ base_path $ runtime_id $ timeout)


let browser_lane_setup_cmd =
  let modes =
    Arg.(
      value
      & opt_all
          (enum
             (List.map
                (fun mode -> Masc_cli_browser_lane_setup.mode_name mode, mode)
                Masc_cli_browser_lane_setup.all_modes))
          []
      & info
          [ "mode" ]
          ~docv:"MODE"
          ~doc:
            "How to connect a browser: addon writes the browser Add-on package of each \
             browser source the workspace runs to .masc/packages/browser-<source> and \
             declares it when no declaration of that source exists, which every other \
             mode also does; ego writes the [browser.live.ego] table so the browser \
             Add-on serves ego lite task spaces. Give it more than once for more than \
             one. Without a mode nothing is written and the current state is printed.")
  in
  let ego_command =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "ego-command" ]
          ~docv:"FILE"
          ~doc:
            "With --mode ego, the ego-browser executable, an absolute path. By default \
             the first ego-browser that answers --version, on PATH or in ~/.local/bin. It \
             must answer with ego lite's and Chromium's versions. A table that is already \
             there keeps its value unless this is given.")
  in
  let no_addon =
    Arg.(
      value
      & flag
      & info
          [ "no-addon" ]
          ~doc:
            "Leave the browser Add-on package and its declaration as they are. Every \
             mode but addon otherwise writes the package and declares it when the \
             workspace has none.")
  in
  Cmd.v
    (Cmd.info
       "browser-lane-setup"
       ~doc:"Connect this workspace's browser lane to a browser."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "It starts no browser: the browser Add-on the server attaches starts it."
         ; `P
             "Every route runs in a browser Lane Add-on, one per browser source, so every \
              mode also writes the package of each source the workspace runs to \
              .masc/packages/browser-<source> and, when the workspace has no declaration of \
              that source, creates browser-<source>.toml in its Lane directory: ego \
              when runtime.toml has its table or the mode writes it. A source \
              whose table the mode writes is declared once that table is written. A declaration's enabled switches its source on or off. An existing \
              declaration is left as it is. \
              The server attaches the Add-ons when it starts and on its maintenance pass. \
              Outside --mode addon a refusal of that step is reported and the mode goes on; \
              --no-addon skips it."
         ; `P
             "--mode ego writes [browser.live.ego]: the ego-browser the browser Add-on runs, \
              after checking that it answers --version. It writes no Space. Declare the Space \
              the Add-on serves as the [browser.live.ego.space] table in runtime.toml, with \
              the Profile it lives in. An existing table keeps its values unless they are \
              named. The server reads the table when it starts."
         ; `P
             "While a server holds this workspace and announces its port, the ego table \
              is planned against the runtime.toml the server holds and saved through it; \
              with nothing holding the workspace it is written to the file. The server's \
              port is MASC_HTTP_PORT, the workspace's saved port or the default. While \
              the server is still starting, while the workspace is held by a process that \
              does not announce that port, or while no local-operator session is available \
              (masc login), nothing is set up."
         ])
    Term.(
      const (fun base_path requested_base_path modes no_addon
                  ego_command ->
        let base_path = Env_config.normalize_masc_base_path_input base_path in
        Masc_cli_browser_lane_setup.run
          ~base_path
          (* The file the server and masc doctor read. *)
          ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
          (* The server's port is resolved without a flag: MASC_HTTP_PORT, the
             workspace's saved port, the default. *)
          ~server_port:
            (resolve_connection_port requested_base_path None
             |> Result.map Workspace_connection.to_int
             |> Result.map_error Workspace_connection.error_message)
          ~modes ~no_addon ~ego_command)
      $ base_path
      $ run_base_path
      $ modes
      $ no_addon
      $ ego_command)

let document_renderer_setup_cmd =
  Cmd.v
    (Cmd.info
       "document-renderer-setup"
       ~doc:"Build the isolated Docker image used for 9-format document rendering."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "Builds masc-document-renderer:latest with LibreOffice, Poppler, pandoc, \
              CJK fonts, and rhwp from this binary's carried image inputs and stamps \
              their SHA-256 digest label. Skips rebuilding when the local image already \
              holds the matching label."
         ])
    Term.(const (fun () -> Masc_cli_document_renderer_setup.run ()) $ const ())

let carried_addon_setup_cmd =
  Cmd.v
    (Cmd.info
       "carried-addon-setup"
       ~doc:"Install the Lane Add-on packages this masc carries."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "For each package this masc carries, it writes the package to \
              .masc/packages/<name>-<revision>-<digest> when that folder does not exist, \
              where <digest> names its contents. For candle-appraiser \
              it builds the Docker image the package names. An existing folder is never \
              rewritten; one that holds other files is reported. An image that already \
              has the label of these files is not built again."
         ; `P
             "dos-machine-host and msx-machine-host run on the host. They are written only \
              with --host-packages, which an install passes when it put their workers \
              beside this masc. webhook, camera, operator-quiz and signal-triggers also \
              run on the host; their worker, masc-addon-worker, is installed with every \
              masc, so they are written without --host-packages. \
              A declaration that names one finds its worker beside masc."
         ; `P
             "A declaration uses one of these packages with package = \"<name>\". This \
              writes no declaration and starts nothing. A package that fails does not \
              stop the others, and the exit status is 1 when any failed."
         ; `P
             "--declared installs the packages the workspace's Lane declarations name \
              with package, and always the four masc-addon-worker runs, so a module \
              made in the Dashboard finds its package. The release installer runs it \
              so on every install."
         ; `P
             "After package setup, an operator who installed masc in their own \
              .local/bin can opt one workspace into a separate refresh. The owner-only \
              masc-operator-addon-setup.workspace file selects that absolute path. \
              The adjacent owner-only masc-operator-addon-setup executable receives \
              --base-path and that path. See the Lane Add-on guide."
         ])
    Term.(
      const (fun base_path declared host_packages ->
        Masc_cli_carried_addon_setup.run
          ~base_path:(Env_config.normalize_masc_base_path_input base_path)
          ~declared ~host_packages)
      $ base_path
      $ Arg.(
          value
          & flag
          & info [ "declared" ]
              ~doc:"Install the packages the workspace's Lane declarations name with package, \
                    and the four masc-addon-worker runs.")
      $ Arg.(
          value
          & flag
          & info [ "host-packages" ]
              ~doc:"Also write the DOS and MSX packages, which run on the host. Pass it only \
                    when their workers are installed beside this masc."))

let voice_local_setup_cmd =
  let voice =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "voice" ]
          ~docv:"NAME"
          ~doc:
            "Speak with this system voice. The name is the whole label say prints, \
             parentheses included, compared without regard to case. A name say does not \
             list is refused and nothing is written: say itself would speak it in another \
             voice without failing, and a bare name that exists in several languages \
             selects one of them silently.")
  in
  let model =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "model" ]
          ~docv:"FILE"
          ~doc:"Listen with whisper-cli, loading this ggml model file.")
  in
  let list_voices =
    Arg.(
      value
      & flag
      & info
          [ "list-voices" ]
          ~doc:"Print the voices this machine has as JSON, and change nothing.")
  in
  Cmd.v
    (Cmd.info
       "voice-local-setup"
       ~doc:"Turn on voice that needs no server."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "say is in the base system of every mac and whisper-cli comes from one brew \
              formula. Both run once and exit, so neither needs a server -- which is why \
              this can run during setup, before there is anything to talk to over HTTP."
         ; `P
             "While a server holds this workspace and announces the port, the changes go \
              to its voice setup route, which saves them and tells its readers. With \
              nothing holding the workspace, the command writes the file itself with the \
              same writer: the same revision guard, and the same refusal to publish a \
              section the loader would reject. A workspace held by any other process \
              stops the command."
         ])
    Term.(
      const (fun base_path requested_base_path cli_port voice model list_voices ->
        if list_voices then Masc_cli_voice.voice_local_voices_exit ()
        else
          (* Resolved here rather than by the shared [port] term: listing
             voices talks to no server, so a port setting it cannot read
             is no reason to refuse it. *)
          match resolve_connection_port requested_base_path cli_port with
          | Error error ->
              prerr_endline (Workspace_connection.error_message error);
              1
          | Ok port ->
              Masc_cli_voice.voice_local_setup_exit ~runtime_config_path_for_base_path base_path
                ~port:(Workspace_connection.to_int port)
                voice model)
      $ base_path
      $ run_base_path
      $ port_argument
      $ voice
      $ model
      $ list_voices)

(* [masc web-search-setup]. The behaviour is in Masc_cli_web_search_setup; this
   is the option table. *)
let web_search_setup_cmd =
  let provider_names = Masc_cli_web_search_setup.provider_names in
  let searxng_url =
    Arg.(value & opt (some string) None
         & info [ "searxng-url" ] ~docv:"URL"
             ~doc:"Address of a SearXNG instance, http or https with a host. Written as \
                   web_search.searxng_url, which also admits the searxng provider.")
  in
  let searxng_url_if_unset =
    Arg.(value & opt (some string) None
         & info [ "searxng-url-if-unset" ] ~docv:"URL"
             ~doc:"Save this SearXNG address only if the workspace has none. Use on its \
                   own. Prints a JSON receipt with the address kept or saved.")
  in
  let check_searxng =
    Arg.(value & flag & info [ "check-searxng" ]
          ~doc:"Print the saved SearXNG address and its JSON search status. Use without change options.")
  in
  let provider =
    Arg.(value & opt (some string) None
         & info [ "provider" ] ~docv:"NAME"
             ~doc:("The provider tried first; the others follow it. One of: "
                   ^ provider_names ^ "."))
  in
  let provider_order =
    Arg.(value & opt (some string) None
         & info [ "provider-order" ] ~docv:"NAMES"
             ~doc:"Comma separated providers, the whole chain in order. A provider named \
                   here without what admits it, its API key or SearXNG's address, fails \
                   on every call, because only the default order filters by that.")
  in
  let fallbacks =
    Arg.(value & opt (some string) None
         & info [ "fallbacks" ] ~docv:"NAMES"
             ~doc:"Comma separated providers tried after --provider.")
  in
  let timeout_sec =
    Arg.(value & opt (some int) None
         & info [ "timeout-sec" ] ~docv:"SECONDS" ~doc:"Request timeout, 1 to 60.")
  in
  let cache_ttl_sec =
    Arg.(value & opt (some float) None
         & info [ "cache-ttl-sec" ] ~docv:"SECONDS"
             ~doc:"How long a result is reused, 0 or more.")
  in
  let unset =
    let dashed key = String.map (function '_' -> '-' | c -> c) (Web_search_setup.key_name key) in
    Arg.(value
         & opt_all (enum (List.map (fun key -> dashed key, key) Web_search_setup.all_of_key)) []
         & info [ "unset" ] ~docv:"KEY"
             ~doc:"Remove this key so its default applies again. Repeat for several.")
  in
  Cmd.v
    (Cmd.info
       "web-search-setup"
       ~doc:"Show what each web search provider needs and write the [web_search] settings."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "With no option it writes nothing and prints each provider's state, the \
              search order a call would use now, and the variable to export for a \
              provider that is missing."
         ; `P
             "Writes only the [web_search] section of runtime.toml, keeping comments \
              and other tables as they are. While a server holds this workspace and \
              announces the port, the section is saved through that server; with nothing \
              holding the workspace the command writes the file itself; any other holder \
              stops the command. An API key is never written: it is read from the \
              environment of the process that starts the server."
         ])
    Term.(
      const (fun base_path port searxng_url searxng_url_if_unset check_searxng provider provider_order
                 fallbacks timeout_sec cache_ttl_sec unset ->
        let base_path = Env_config.normalize_masc_base_path_input base_path in
        Masc_cli_web_search_setup.run ~base_path ~port
          ~searxng_url ~searxng_url_if_unset ~check_searxng ~provider ~provider_order ~fallbacks
          ~timeout_sec ~cache_ttl_sec ~unset)
      $ base_path
      $ port
      $ searxng_url
      $ searxng_url_if_unset
      $ check_searxng
      $ provider
      $ provider_order
      $ fallbacks
      $ timeout_sec
      $ cache_ttl_sec
      $ unset)

(* [masc config set]. The behaviour is in Masc_cli_config_set; this is the
   argument table. *)
let config_set_cmd =
  let assignments =
    Arg.(non_empty & pos_all string []
         & info [] ~docv:"KEY=VALUE"
             ~doc:"A runtime.toml key as the settings registry names it, such as \
                   autonomous.enabled, and the value to write. Repeat for several: \
                   they are written in one commit or not at all.")
  in
  Cmd.v
    (Cmd.info
       "set"
       ~doc:"Write keys of runtime.toml."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "Writes each KEY=VALUE into the runtime.toml the server reads for the \
              workspace, through the same locked writer as web-search-setup, keeping \
              comments and other tables as they are. A key the settings registry \
              does not name, or a value that is not the kind the key holds, is \
              refused and nothing is written."
         ; `P
             "When a server holds the workspace and announces the port, the keys are \
              saved through it: it is the one writer of runtime.toml while it runs, and \
              it tells its readers. This uses the local-operator session kept by \
              masc login. With nothing holding the workspace, the file is written here. \
              A workspace held by a process that does not announce the port (another \
              port, or a server that announces none) stops the command, and nothing is \
              written."
         ; `P
             "A workspace with no runtime.toml is seeded the way server start seeds \
              it, so a script can set a key before the first start. What a value \
              means (a blank wake prompt, an address a guest cannot use) is checked \
              when the server starts, not here."
         ])
    Term.(
      const (fun base_path port assignments ->
        let base_path = Env_config.normalize_masc_base_path_input base_path in
        Masc_cli_config_set.run ~base_path ~port ~assignments)
      $ base_path
      $ port
      $ assignments)

let config_cmd =
  Cmd.group
    (Cmd.info "config" ~doc:"Write the workspace configuration.")
    [ config_set_cmd ]

(* A probe is a call of the operator. As a host tool it
   publishes its access after its own judgment, and the client starts only on
   an account that access allows (plan D2-5 for Claude Code, D2-6 for Codex). *)
let runtime_probe_account ~base_path account =
  Result.bind
    (Runtime_account_access.publish_host_tool ~base_path
       ~config_dir:(Env_config_core.masc_config_dir_opt ()))
    (fun () ->
      Runtime_account_access.authorize Runtime_account_access.Operator_call account
      |> Result.map_error (fun refusal ->
        Runtime_account_access.refusal_to_string refusal, []))

let runtime_probe_refused (first, rest) =
  print_string "account-not-authorized\n";
  Printf.eprintf "%s\n" (String.concat "; " (first :: rest));
  5

let runtime_probe_cmd_exit base_path runtime_id =
  let runtime_config_path = runtime_config_path_for_base_path base_path in
  match Runtime_model_catalog_boot.load_standalone_list ~config_path:runtime_config_path with
  | Error detail ->
      Printf.eprintf "runtime-probe failed: %s\n" detail;
      1
  | Ok (runtimes, _default, _, _, _) -> (
      match
        List.find_opt
          (fun (rt : Runtime_instance.t) -> String.equal rt.id runtime_id)
          runtimes
      with
      | None ->
          Printf.eprintf "runtime-probe: runtime %S is not configured\n" runtime_id;
          4
      | Some (runtime : Runtime_instance.t) -> (
          match runtime.execution with
          | Runtime_execution.Agent_core _ ->
              print_string "not-a-subscription\n";
              Printf.eprintf
                "runtime %S is an HTTP provider; probe its endpoint instead\n"
                runtime_id;
              2
          | Runtime_execution.Acp exec ->
              print_string "unsupported\n";
              Printf.eprintf "runtime %S (acp:%s) exposes no login probe\n"
                runtime_id (Runtime_acp_client.driver_to_string exec.driver);
              3
          | Runtime_execution.Claude_code exec ->
              (match runtime_probe_account ~base_path exec.account_home with
               | Error reasons -> runtime_probe_refused reasons
               | Ok account ->
              Eio_main.run @@ fun env ->
              let bound =
                Float.min runtime_probe_subscription_timeout_s exec.timeout_s
              in
              let config =
                { (Runtime_claude_code.default_config ~cwd:base_path) with
                  cli_path = exec.cli_path
                ; model = exec.model
                ; admission_timeout_s = bound
                }
              in
              (match
                 Runtime_claude_code.probe_subscription
                   ~mgr:(Posix_spawn_process_mgr.foreground_mgr
                     ~clock:(Eio.Stdenv.clock env)
                     ~grace_seconds:Process_eio.child_exit_grace_seconds)
                   ~clock:(Eio.Stdenv.clock env)
                   ~cwd:Eio.Path.(Eio.Stdenv.fs env / base_path)
                   ~account
                   config
               with
               | Ok sub ->
                   Printf.printf
                     "configured authentication=%s api_provider=%s\n"
                     (Runtime_claude_code.authentication_to_string sub.authentication)
                     (Runtime_claude_code.api_provider_to_string sub.api_provider);
                   0
               | Error e ->
                   print_string "not-authenticated\n";
                   Printf.eprintf "%s\n" (Runtime_claude_code.error_to_string e);
                   1))
          | Runtime_execution.Codex_app_server exec ->
              (match runtime_probe_account ~base_path exec.account_home with
               | Error reasons -> runtime_probe_refused reasons
               | Ok account ->
              Eio_main.run @@ fun env ->
              let bound =
                Float.min runtime_probe_subscription_timeout_s exec.timeout_s
              in
              let config =
                { (Runtime_codex_app_server.default_config ()) with
                  cli_path = exec.cli_path
                ; model = exec.model
                ; admission_timeout_s = bound
                }
              in
              (match
                 Runtime_codex_app_server.probe_subscription
                   ~mgr:(Posix_spawn_process_mgr.foreground_mgr
                     ~clock:(Eio.Stdenv.clock env)
                     ~grace_seconds:Process_eio.child_exit_grace_seconds)
                   ~clock:(Eio.Stdenv.clock env)
                   ~cwd:Eio.Path.(Eio.Stdenv.fs env / base_path)
                   ~account
                   config
               with
               | Ok result ->
                   Printf.printf "configured authentication=%s\n"
                     (Runtime_codex_app_server.authentication_to_string result.subscription);
                   0
               | Error e ->
                   print_string "not-authenticated\n";
                   Printf.eprintf "%s\n"
                     (Runtime_codex_app_server.error_to_string e);
                   1))))

let runtime_probe_id =
  let doc = "Runtime id (provider.model) to probe for subscription sign-in" in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"RUNTIME_ID" ~doc)

let runtime_probe_cmd =
  let doc =
    "Report whether a subscription runtime (Claude Code / Codex) is signed in."
  in
  let info = Cmd.info "runtime-probe" ~doc in
  Cmd.v info Term.(const runtime_probe_cmd_exit $ base_path $ runtime_probe_id)

let runtime_token_sample_cmd =
  let runtime_ids =
    Arg.(non_empty & opt_all string [] & info [ "runtime" ] ~docv:"RUNTIME_ID"
           ~doc:"Exact runtime ID to sample. Repeat to compare runtimes.")
  in
  let scenario_path =
    Arg.(required & opt (some file) None & info [ "scenario" ] ~docv:"JSON"
           ~doc:"JSON with system_prompt and a nonempty prompts array. Makes live model calls.")
  in
  let request_id =
    Arg.(value & opt (some string) None & info [ "request-id" ] ~docv:"UUIDV7"
           ~doc:"Submit once under this ID to the running workspace server. A repeated submission or a receipt recovered after interruption prints the receipt and exits 3.")
  in
  let run base_path port scenario_path runtime_ids request_id =
    Masc_cli_runtime_sample.run ~base_path ~port ~request_id
      ~config_path:(runtime_config_path_for_base_path base_path)
      ~scenario_path ~runtime_ids
  in
  Cmd.v (Cmd.info "runtime-token-sample"
           ~doc:"Record configured Agent Core conversation usage as JSONL. A running workspace server shares its provider permits across clients. Without a server, this process owns its permits.")
    Term.(const run $ base_path $ port $ scenario_path $ runtime_ids $ request_id)

let runtime_token_sample_status_cmd =
  let request_id = Arg.(required & pos 0 (some string) None & info [] ~docv:"UUIDV7"
    ~doc:"Request ID printed by the original hosted sample.") in
  let run base_path port request_id = Masc_cli_runtime_sample.status ~base_path ~port ~request_id in
  Cmd.v (Cmd.info "runtime-token-sample-status"
           ~doc:"Read a hosted sample receipt and its last recorded state without contacting a provider.")
    Term.(const run $ base_path $ port $ request_id)

let schedule_prune_cmd_exit base_path =
  let config = Workspace_utils.default_config base_path in
  match Schedule_service.prune config with
  | Error err ->
      prerr_endline (Schedule_service.service_error_to_string err);
      1
  | Ok (_, count) ->
      Printf.printf "Successfully pruned %d completed schedule(s).\n" count;
      0

let schedule_prune_cmd =
  let doc =
    "Prune completed (Succeeded/Failed/Cancelled/Expired) schedules and associated executions."
  in
  let info = Cmd.info "schedule-prune" ~doc in
  Cmd.v info Term.(const schedule_prune_cmd_exit $ base_path)

(* ── masc keeper-create ──────────────────────────────────────────────────

   The one path that creates a keeper without an MCP client. It exists because
   the tool that did the creating could not set [network_mode]: the descriptor
   did not declare it and the create branch dropped it, so a keeper made to
   search the web landed with no network and its operator edited the TOML by
   hand afterwards. This command refuses to send a declaration that leaves the
   field unsaid. *)

let keeper_create_name =
  let doc = "Keeper handle to create. Required unless --edit is given." in
  Arg.(value & opt string "" & info [ "name" ] ~docv:"NAME" ~doc)

let keeper_create_instructions =
  let doc =
    "What this keeper is for, written verbatim into its TOML declaration."
  in
  Arg.(value & opt string "" & info [ "instructions" ] ~docv:"TEXT" ~doc)

let keeper_create_sandbox_profile =
  let doc =
    "Sandbox isolation profile: docker, microvm or remote_ssh. Required unless \
     --edit is given; a creation without one is refused by the server. The \
     spelling is the server's to judge, not this command's."
  in
  Arg.(value & opt string "" & info [ "sandbox-profile" ] ~docv:"PROFILE" ~doc)

let keeper_create_sandbox_image =
  let doc =
    Printf.sprintf
      "Name of the image the keeper's container runs in, from the host's image \
       catalog (sandbox-images.toml). Required with --sandbox-profile docker \
       or microvm: the server refuses a keeper that names none rather than \
       choosing one for it. %s carries no language toolchain; a keeper that \
       builds code names an image that does."
      Keeper_sandbox_image_version.(base_embedded.name)
  in
  Arg.(value & opt (some string) None & info [ "sandbox-image" ] ~docv:"NAME" ~doc)

let keeper_create_network_mode =
  (* Spellings and behaviour both come from the typed owner through
     [Masc_cli_keeper_create.network_mode_behaviours], so a mode the owner
     gains is in this help text without an edit here. *)
  let doc =
    Printf.sprintf
      "Whether the sandbox guest reaches the network: %s. Required: the \
       server's own default for docker and microvm is none, which is why this \
       command will not send a declaration that leaves it unsaid. %s"
      (String.concat ", " (List.map fst Masc_cli_keeper_create.network_mode_behaviours))
      (String.concat
         " "
         (List.map
            (fun (spelling, behaviour) -> Printf.sprintf "With %s, %s" spelling behaviour)
            Masc_cli_keeper_create.network_mode_behaviours))
  in
  Arg.(value & opt (some string) None & info [ "network-mode" ] ~docv:"MODE" ~doc)

let keeper_create_microvm_backend =
  let doc =
    Printf.sprintf
      "MicroVM runtime (%s), valid only with --sandbox-profile microvm. \
       Linux requires an explicit backend; the server validates the selection."
      (String.concat ", " Keeper_microvm_backend.valid_strings)
  in
  Arg.(value & opt (some string) None & info [ "microvm-backend" ] ~docv:"BACKEND" ~doc)

let keeper_create_remote_endpoint =
  let doc =
    "Endpoint registry name under [exec.ssh.endpoints.<name>] in runtime.toml. \
     The server requires one with --sandbox-profile remote_ssh."
  in
  Arg.(
    value & opt (some string) None & info [ "remote-endpoint" ] ~docv:"NAME" ~doc)

let keeper_create_mention_target =
  let doc =
    "Direct-mention token that wakes this keeper. Repeatable. Omitted \
     entirely, the server uses the keeper's own name."
  in
  Arg.(
    value & opt_all string [] & info [ "mention-target" ] ~docv:"TOKEN" ~doc)

let keeper_create_board_interest =
  let doc =
    "Semantic topic for targetless Board discovery. Repeatable. Omit every \
     value, or pass none in the editor form, to keep targetless discovery off."
  in
  Arg.(
    value & opt_all string [] & info [ "board-interest" ] ~docv:"TOPIC" ~doc)

let keeper_create_skill =
  let doc =
    "Exact Keeper Skill name to select. Repeatable. Omitted entirely, the \
     selection is left to the server."
  in
  Arg.(value & opt_all string [] & info [ "skill" ] ~docv:"NAME" ~doc)

let keeper_create_no_skills =
  let doc =
    "Select no Skills at all. This is the empty selection, which repeating \
     --skill zero times cannot say: omitting --skill leaves the selection \
     alone, and this clears it."
  in
  Arg.(value & flag & info [ "no-skills" ] ~doc)

let keeper_create_max_context_override =
  let doc = "Absolute context token limit for this keeper. 0 clears it." in
  Arg.(
    value
    & opt (some int) None
    & info [ "max-context-override" ] ~docv:"N" ~doc)

let keeper_create_activation_mode =
  Arg.(value & opt (some (enum ["manual", "manual"; "on_demand", "on_demand";
                               "autonomous", "autonomous"])) None
       & info ["activation-mode"] ~docv:"MODE"
           ~doc:"Activation: manual, on_demand, or autonomous.")

(* These options name the request target. The workspace named by [--base-path]
   supplies the local-operator credential and the saved port when the command
   resolves its target through the workspace configuration. *)
let keeper_create_host =
  let doc =
    "Loopback host of the running masc server this declaration is sent to \
     (127.0.0.1, localhost, or ::1). Non-loopback hosts are refused before \
     any socket opens because local-operator Admin credentials are strictly \
     loopback-only. Without it, the host is found as the server finds the \
     address it binds: MASC_HOST, [transport] host of the workspace's \
     runtime.toml, then the runtime.toml this masc build carries. A server \
     bound to 0.0.0.0 is reached on 127.0.0.1."
  in
  resolved_host Arg.(value & opt (some string) None & info [ "host" ] ~docv:"HOST" ~doc)

let keeper_create_port =
  let doc =
    "Port of the running masc server this declaration is sent to. This is a \
     request target, not a port to listen on. Without it, the port is found \
     as every other command finds it: MASC_HTTP_PORT, the workspace's saved \
     port, then the default port."
  in
  resolved_port Arg.(value & opt (some int) None & info [ "p"; "port" ] ~docv:"PORT" ~doc)

let keeper_create_edit =
  let doc =
    "Fill the declaration in the editor named by the EDITOR or VISUAL \
     environment variable, instead of passing flags. Needs a terminal, and it \
     cannot be combined with the declaration flags."
  in
  Arg.(value & flag & info [ "edit" ] ~doc)

let keeper_create_flags_term =
  let build
        name
        instructions
        sandbox_profile
        sandbox_image
        network_mode
        microvm_backend
        remote_endpoint
        mention_targets
        board_interests
        skill_names
        no_skills
        max_context_override
        activation_mode
    : (Masc_cli_keeper_create.flags, string) result
    =
    let selected_skills =
      match skill_names, no_skills with
      | _ :: _, true ->
        Error
          "masc keeper-create: --skill and --no-skills contradict each other. \
           Nothing was created."
      | [], true -> Ok (Some [])
      | [], false -> Ok None
      | (_ :: _ as names), false -> Ok (Some names)
    in
    match selected_skills with
    | Error message -> Error message
    | Ok skills ->
      Masc_cli_keeper_create.flags_of_strings
        ~name ~instructions ~sandbox_profile ~sandbox_image ~network_mode
        ~microvm_backend ~remote_endpoint ~mention_targets ~board_interests
        ~skills ~max_context_override ~activation_mode
  in
  Term.(
    const build
    $ keeper_create_name
    $ keeper_create_instructions
    $ keeper_create_sandbox_profile
    $ keeper_create_sandbox_image
    $ keeper_create_network_mode
    $ keeper_create_microvm_backend
    $ keeper_create_remote_endpoint
    $ keeper_create_mention_target
    $ keeper_create_board_interest
    $ keeper_create_skill
    $ keeper_create_no_skills
    $ keeper_create_max_context_override
    $ keeper_create_activation_mode)

(* [--edit] takes the whole declaration from the editor, so a flag passed
   alongside it would be read by nobody. Naming the conflict costs one
   comparison; dropping the flags silently is the shape this command exists to
   stop. *)
let keeper_create_flags_are_absent (flags : Masc_cli_keeper_create.flags) =
  String.equal (String.trim flags.name) ""
  && String.equal (String.trim flags.instructions) ""
  && Option.is_none flags.sandbox_profile
  && Option.is_none flags.sandbox_image
  && Option.is_none flags.network_mode
  && Option.is_none flags.microvm_backend
  && Option.is_none flags.remote_endpoint
  && List.is_empty flags.mention_targets
  && List.is_empty flags.board_interests
  && Option.is_none flags.skills
  && Option.is_none flags.max_context_override
  && Option.is_none flags.activation_mode

let keeper_create_edit_conflict_message =
  "masc keeper-create: --edit takes the declaration from the editor, so it \
   cannot be combined with the declaration flags. Nothing was created."

let keeper_create_declaration_from_editor () =
  match
    Masc_cli_keeper_create.form_input_refusal
      ~stdin_is_tty:(Unix.isatty Unix.stdin)
      ~editor:(Masc_cli_editor.editor_command ())
  with
  | Some message -> Error message
  | None ->
    (* This process is not a TUI: it never left cooked mode, so there is no
       terminal state to hand back and none to reclaim. *)
    (match
       Masc_cli_editor.roundtrip
         ~restore:(fun () -> ())
         ~reenter:(fun () -> ())
         Masc_cli_keeper_create.form_stem
     with
     | Error abort ->
       Error
         (Printf.sprintf
            "masc keeper-create --edit: %s. Nothing was created."
            (Masc_cli_editor.abort_detail ~ko:false abort))
     | Ok edited -> Masc_cli_keeper_create.declaration_of_form edited)

(* The keeper name becomes a path segment in the request URL, so it is both
   checked and encoded. [Keeper_config.validate_name] runs first and admits
   only [A-Za-z0-9._-], which makes the encoding a no-op today -- and that is
   the reason to have it rather than to skip it: relying on the two staying in
   step leaves a widened name grammar to show up as a malformed request line.
   The TUI's own keeper calls encode the same segment.

   Authentication uses the workspace's loopback local-operator Admin session
   under [<base_path>/.masc/auth/local-operator.{session,key}] and fails closed
   when [--host] is non-loopback or no local-operator credential is available. *)
let keeper_lifecycle_post ~action ~base_path ~host ~port ~keeper_name
      ~declaration =
  match Masc_cli_keeper_create.target_origin ~host ~port with
  | Error message ->
    prerr_endline message;
    2
  | Ok origin ->
    let url =
      Printf.sprintf
        "%s/api/v1/keepers/%s/%s"
        origin
        (Uri.pct_encode keeper_name)
        (match action with `Up -> "up" | `Boot -> "boot")
    in
    let body = Yojson.Safe.to_string declaration in
    (* The wait below has no fixed end, so say what it is waiting for. Setup
       draws its own progress for the boot and gets no extra line. *)
    (match action with
     | `Up ->
       prerr_endline
         (Printf.sprintf
            "Waiting for the server to start %s. A remote_ssh keeper waits \
             while the server checks its endpoint."
            keeper_name)
     | `Boot -> ());
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Eio_context.set_env env;
          Eio_context.set_switch sw;
          Eio_context.set_net (Eio.Stdenv.net env);
          Eio_context.set_clock (Eio.Stdenv.clock env);
          (* The server answers an up or a boot only when the work ends: once
             the keepalive lane is running, after the sandbox preflight. A
             remote_ssh preflight alone runs one ssh command per check, each
             under the endpoint's own timeout, and took 13s against a live
             endpoint. A fixed request window shorter than that work reports
             a keeper that was created as a failure, so this request waits
             for the answer, as the TUI's [Until_answer] posts do. A server
             that cannot be reached still fails at connect, as before. *)
          Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
            let clock = Eio.Stdenv.clock env in
            let post_with headers =
              Masc_http_client.post_sync ~clock ~url ~headers ~body ()
            in
            match
              Masc_cli_owner_upgrade.ensure_local_operator_session ~clock ~origin ~base_path
            with
            | Error reason -> Masc_cli_keeper_create.Unauthorized reason
            | Ok cookie ->
              let response =
                match post_with (Masc_cli_owner_upgrade.session_headers ~origin cookie) with
                | Ok (401, first_body) when Authz_local_operator.has_key ~base_path ->
                  (match
                     Masc_cli_owner_upgrade.refresh_local_operator_session ~clock ~origin ~base_path
                   with
                   | Ok refreshed ->
                     post_with (Masc_cli_owner_upgrade.session_headers ~origin refreshed)
                   | Error _ -> Ok (401, first_body))
                | Ok _ | Error _ as other -> other
              in
              (match response with
               | Error message -> Masc_cli_keeper_create.Unreachable message
               | Ok (status, response_body) ->
                 Masc_cli_keeper_create.outcome_of_response ~status ~body:response_body))))
    in
    let text, code =
      match action, outcome with
      | `Boot, (Masc_cli_keeper_create.Created _ | Masc_cli_keeper_create.Reconfigured _) -> "imp is running.", 0
      | ( `Up
        , ( Masc_cli_keeper_create.Created _
          | Masc_cli_keeper_create.Reconfigured _
          | Masc_cli_keeper_create.Revision_conflict
          | Masc_cli_keeper_create.Unauthorized _
          | Masc_cli_keeper_create.Refused _
          | Masc_cli_keeper_create.Unreachable _ ) )
      | ( `Boot
        , ( Masc_cli_keeper_create.Revision_conflict
          | Masc_cli_keeper_create.Unauthorized _
          | Masc_cli_keeper_create.Refused _
          | Masc_cli_keeper_create.Unreachable _ ) ) -> Masc_cli_keeper_create.render outcome
    in
    if code = 0 then print_endline text else prerr_endline text;
    code

let keeper_create_cmd_exit base_path host port flags_result edit =
  let declaration_result =
    match edit, flags_result with
    | true, Ok flags when not (keeper_create_flags_are_absent flags) ->
      Error keeper_create_edit_conflict_message
    | true, Error _ -> Error keeper_create_edit_conflict_message
    | true, Ok _ -> keeper_create_declaration_from_editor ()
    | false, Error message -> Error message
    | false, Ok (flags : Masc_cli_keeper_create.flags) ->
      (match Masc_cli_keeper_create.declaration_of_flags flags with
       | Error message -> Error message
       | Ok declaration -> Ok (declaration, String.trim flags.name))
  in
  match declaration_result with
  | Error message ->
    prerr_endline message;
    2
  | Ok (declaration, keeper_name) ->
    if not (Keeper_config.validate_name keeper_name)
    then (
      prerr_endline (Keeper_config.invalid_name_error keeper_name);
      prerr_endline "Nothing was created.";
      2)
    else
      keeper_lifecycle_post ~action:`Up ~base_path ~host ~port ~keeper_name
        ~declaration

let keeper_create_cmd =
  let doc = "Create a keeper from the command line." in
  let example =
    String.concat
      "\n"
      [ "  masc keeper-create --name scout --sandbox-profile docker"
      ; "                     --sandbox-image base --network-mode inherit"
      ; "                     --instructions 'Search the web.'"
      ; ""
      ; "  masc keeper-create --edit"
      ]
  in
  let man =
    [ `S Manpage.s_description
    ; `P
        "Sends one create-or-update declaration to a local running server at \
         --host/--port. The keeper starts immediately: the server boots it \
         inside the same call, and a create answers only once its keepalive \
         lane is running. This command waits for that answer: a remote_ssh \
         keeper can take longer than a usual request while the server checks \
         its endpoint."
    ; `P
        "--host must be a loopback address (127.0.0.1, localhost, or ::1). \
         --base-path selects the workspace whose local-operator Admin credential \
         is under <base_path>/.masc/auth/local-operator.{session,key}. \
         Without --port, the target port comes from MASC_HTTP_PORT, then the \
         selected workspace's saved port, then the default port. Use --base-path \
         for a scratch workspace and pass --port to select its server explicitly."
    ; `P
        "Operator Keeper creation requires an active Admin browser session. \
         This command authenticates strictly through the loopback \
         local-operator session and fails closed without sending any request \
         when --host is non-loopback or the local-operator credential is \
         missing."
    ; `P
        "--network-mode is required, on the flags and in the --edit form \
         alike. The server's default for docker and microvm is none, which \
         gives the guest no network at all, so a keeper whose work is web \
         search or repository traffic has to say here which network it gets. \
         This command refuses rather than choosing for you. The modes, from \
         the server's own list:"
    ]
    (* One item per mode, rendered from the typed owner: a mode the owner
       gains is in this manpage without an edit here. *)
    @ List.map
        (fun (spelling, behaviour) -> `I (spelling, behaviour))
        Masc_cli_keeper_create.network_mode_behaviours
    @ [ `P
          "Naming a keeper that already exists reconfigures it instead of \
           making a second one, and this command says so. Read what the \
           required flags do on that path: --sandbox-profile and \
           --network-mode are sent on every invocation, so they overwrite the \
           existing keeper's isolation with whatever was typed. --instructions \
           is the opposite -- left blank it is not sent, and the existing text \
           stands. To change only the instructions, restate the profile and \
           the network mode the keeper already has."
      ; `S Manpage.s_examples
      ; `Pre example
      ]
  in
  let info = Cmd.info "keeper-create" ~doc ~man in
  Cmd.v
    info
    Term.(
      const keeper_create_cmd_exit
      $ base_path
      $ keeper_create_host
      $ keeper_create_port
      $ keeper_create_flags_term
      $ keeper_create_edit)

let keeper_github_keeper_arg =
  let doc = "Keeper name whose GitHub CLI identity is managed." in
  Arg.(required & opt (some string) None & info [ "keeper" ] ~docv:"NAME" ~doc)

let keeper_github_hostname_arg =
  let doc = "GitHub hostname." in
  Arg.(value & opt string Keeper_github_identity.default_hostname & info [ "hostname" ] ~docv:"HOST" ~doc)

(* Resolve the Keeper a [keeper github] subcommand names, the same way for
   every subcommand, before handing it the config and its effective meta. *)
let with_keeper_github_meta base_path keeper_name run =
  let config = Workspace_utils.default_config base_path in
  if not (Keeper_config.validate_name keeper_name)
  then (
    prerr_endline (Printf.sprintf "invalid keeper name: %s" keeper_name);
    1)
  else
    (* Effective meta, not persisted meta: [sandbox_profile] is TOML-owned
       and a persisted read answers with the default, which would send every
       Keeper's login to this host. *)
    match Keeper_meta_store.read_effective_meta config keeper_name with
    | Error message ->
      prerr_endline message;
      1
    | Ok None ->
      prerr_endline (Printf.sprintf "keeper %S not found" keeper_name);
      1
    | Ok (Some meta) -> run ~config ~meta
;;

let keeper_github_action_cmd name doc run =
  let invoke base_path keeper_name hostname =
    with_keeper_github_meta base_path keeper_name (fun ~config ~meta ->
      run ~config ~meta ~hostname)
  in
  Cmd.v
    (Cmd.info name ~doc)
    Term.(
      const invoke
      $ base_path
      $ keeper_github_keeper_arg
      $ keeper_github_hostname_arg)

(* The scopes the TUI and the dashboard let an operator tick, offered here by
   the same names. Parsed by cmdliner into the closed type, so a name the
   server does not offer is refused before any login starts. *)
let keeper_github_login_scope_arg =
  let choices =
    List.map
      (fun scope -> (Keeper_github_identity.login_scope_to_string scope, scope))
      Keeper_github_identity.all_login_scopes
  in
  let doc =
    Printf.sprintf
      "A GitHub scope to ask for beyond gh's minimum (repo, read:org, gist). \
       Repeat for more than one. One of: %s. Logging in again without it \
       replaces a token that had it with one that does not."
      (String.concat ", " (List.map fst choices))
  in
  Arg.(value & opt_all (enum choices) [] & info [ "scope" ] ~docv:"SCOPE" ~doc)

let keeper_github_cmd =
  let login =
    let run ~config ~(meta : Keeper_meta_contract.keeper_meta) ~hostname ~scopes =
        (* This subcommand runs under [Cmd.eval'], outside the [Eio_main.run]
           that only the server's [start] enters, and both lanes need a runtime.
           The remote lane opens an Eio switch per remote command, which without
           a runtime raises [Effect.Unhandled]. The host lane runs, but an
           uninitialized [Process_eio] takes the fallback that collects the
           child's output and replays it after exit, so a device flow would show
           its one-time code only once the wait for that code had expired. *)
        Eio_main.run
        @@ fun env ->
        Process_eio.init
          ~cwd_default:(Eio.Stdenv.cwd env)
          ~proc_mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env);
        match Keeper_github_login_lane.for_keeper ~config ~meta ~hostname with
        | Error message ->
          prerr_endline message;
          1
        | Ok lane -> Keeper_github_identity.run_cli_login ~lane ~scopes
    in
    let invoke base_path keeper_name hostname scopes =
      with_keeper_github_meta base_path keeper_name (fun ~config ~meta ->
        run ~config ~meta ~hostname ~scopes)
    in
    Cmd.v
      (Cmd.info "login" ~doc:"Log a Keeper into GitHub CLI.")
      Term.(
        const invoke
        $ base_path
        $ keeper_github_keeper_arg
        $ keeper_github_hostname_arg
        $ keeper_github_login_scope_arg)
  in
  let set_token =
    let invoke base_path keeper_name hostname =
      let config = Workspace_utils.default_config base_path in
      if not (Keeper_config.validate_name keeper_name)
      then (
        prerr_endline (Printf.sprintf "invalid keeper name: %s" keeper_name);
        1)
      else
        let token =
          if Unix.isatty Unix.stdin then (
            prerr_string "Enter GitHub personal access token (PAT): ";
            flush stderr;
            String.trim (read_line ()))
          else String.trim (In_channel.input_all stdin)
        in
        if String.equal token "" then (
          prerr_endline "token must not be empty";
          1)
        else
          match Keeper_meta_store.read_effective_meta config keeper_name with
          | Error message ->
            prerr_endline message;
            1
          | Ok None ->
            prerr_endline (Printf.sprintf "keeper %S not found" keeper_name);
            1
          | Ok (Some meta) ->
            Eio_main.run
            @@ fun env ->
            Process_eio.init
              ~cwd_default:(Eio.Stdenv.cwd env)
              ~proc_mgr:(Eio.Stdenv.process_mgr env)
              ~clock:(Eio.Stdenv.clock env);
            match Keeper_github_login_lane.for_keeper ~config ~meta ~hostname with
            | Error message ->
              prerr_endline message;
              1
            | Ok lane ->
              Keeper_github_identity.run_cli_set_token
                ~lane
                ~base_path:config.Workspace.base_path
                ~keeper_name:meta.Keeper_meta_contract.name
                ~token
    in
    Cmd.v
      (Cmd.info "set-token"
         ~doc:"Set a personal access token (e.g. Fine-grained PAT) for a Keeper, read from standard input.")
      Term.(
        const invoke
        $ base_path
        $ keeper_github_keeper_arg
        $ keeper_github_hostname_arg)
  in
  (* Status reads the machine the login was written to, so a Remote_ssh
     Keeper answers from its endpoint and needs the same runtime [login] opens.
     Logout still runs [gh auth logout] against this host's directory. *)
  let status =
    keeper_github_action_cmd
      "status"
      "Observe stored and effective Keeper GitHub identities."
      (fun ~config ~(meta : Keeper_meta_contract.keeper_meta) ~hostname ->
        Eio_main.run
        @@ fun env ->
        Process_eio.init
          ~cwd_default:(Eio.Stdenv.cwd env)
          ~proc_mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env);
        Keeper_github_identity.run_cli_status ~observe:(fun () ->
          Keeper_github_login_lane.observe ~config ~meta ~hostname))
  in
  let logout =
    keeper_github_action_cmd
      "logout"
      "Remove a Keeper GitHub CLI login."
      (fun ~config ~(meta : Keeper_meta_contract.keeper_meta) ~hostname ->
        Keeper_github_identity.run_cli_logout
          ~config
          ~keeper_name:meta.Keeper_meta_contract.name
          ~hostname)
  in
  Cmd.group
    (Cmd.info "keeper-github" ~doc:"Manage Keeper-specific GitHub CLI identity.")
    [ login; set_token; status; logout ]

let identity_cmd =
  let provider_arg =
    let doc = "Declaration id, as in config/identity/<id>.toml." in
    Arg.(required & pos 0 (some string) None & info [] ~docv:"PROVIDER" ~doc)
  in
  let probe =
    Cmd.v
      (Cmd.info "probe"
         ~doc:
           "Ask a declared provider's MCP server, with no credential and from this host, what \
            it would take to attach.")
      Term.(
        const (fun base_path provider_id -> Masc_cli_identity.probe ~base_path ~provider_id)
        $ base_path
        $ provider_arg)
  in
  let attach =
    let keeper_arg =
      let doc = "Keeper to attach the provider to." in
      Arg.(required & opt (some string) None & info [ "keeper" ] ~docv:"KEEPER" ~doc)
    in
    Cmd.v
      (Cmd.info "attach"
         ~doc:
           "Ask the running server to attach a Keeper to a declared provider, as the Keeper's \
            screen does. Prints the sign-in URL when the provider needs one.")
      Term.(
        const (fun base_path port keeper provider_id ->
          Masc_cli_identity.attach ~base_path ~port ~keeper ~provider_id)
        $ base_path
        $ port
        $ keeper_arg
        $ provider_arg)
  in
  Cmd.group
    (Cmd.info "identity" ~doc:"Outside services a workspace declares for its Keepers.")
    [ probe; attach ]

let build_commit_cmd_exit () =
  match Build_identity.embedded_commit with
  | Some commit ->
      print_endline commit;
      0
  | None ->
      prerr_endline "build commit is not embedded";
      1

let build_commit_cmd =
  let doc = "Print the Git commit embedded in this server binary at build time." in
  Cmd.v (Cmd.info "build-commit" ~doc) Term.(const build_commit_cmd_exit $ const ())

let with_official_cli_path client ~command run =
  match Runtime_official_cli_install.spawn_path client ~command with
  | Ok path -> run path
  | Error error ->
    prerr_endline (Runtime_official_cli_install.path_error_message error);
    1

let runtime_codex_models_cmd =
  let cli = Arg.(value & opt string "codex" & info ["cli-path"] ~docv:"EXECUTABLE") in
  let account_home = Arg.(value & opt (some string) None & info ["account-home"]
    ~docv:"DIRECTORY" ~doc:"Selected CODEX_HOME for metadata discovery.") in
  let run base_path cli_path account_home =
    with_official_cli_path Codex ~command:cli_path (fun cli_path ->
      Masc_cli_codex_models.run ~base_path ~cli_path
        ~account_home ~timeout_s:runtime_probe_subscription_timeout_s)
  in
  Cmd.v (Cmd.info "runtime-codex-models" ~doc:"Refresh selected Codex model metadata in an isolated connection home without a model turn. The workspace decides whether the operator may start Codex on the account.")
    Term.(const run $ base_path $ cli $ account_home)

let runtime_account_login_cmd =
  let client = Arg.(required & opt (some (enum
      [ "codex", Runtime_setup_login_client.Codex_home; "claude", Runtime_setup_login_client.Claude_home ])) None
    & info ["client"] ~docv:"CLIENT" ~doc:"The official client to sign in: codex or claude.") in
  let cli = Arg.(value & opt (some string) None & info ["cli-path"] ~docv:"EXECUTABLE"
    ~doc:"The client's executable; its usual command name when omitted.") in
  let account_home = Arg.(required & opt (some string) None & info ["account-home"]
    ~docv:"DIRECTORY" ~doc:"Explicit account home runtime.toml declares; never inherited from the caller.") in
  let run client cli_path account_home =
    let install_client = match client with
      | Runtime_setup_login_client.Codex_home -> Runtime_official_cli_install.Codex
      | Claude_home -> Runtime_official_cli_install.Claude in
    let command = match cli_path with
      | Some command -> command
      | None -> Runtime_official_cli_install.name install_client in
    with_official_cli_path install_client ~command (fun cli_path ->
      Masc_cli_account_login.run ~client ~cli_path ~account_home) in
  Cmd.v (Cmd.info "runtime-account-login"
    ~doc:"Run the official sign-in for a declared Codex or Claude Code account home with the environment /login gives that client.")
    Term.(const run $ client $ cli $ account_home)

let runtime_setup_render_cmd =
  let spec = Arg.(required & opt (some string) None & info ["spec"] ~doc:"Private setup JSON file.") in
  let workspace = Arg.(value & opt (some string) None & info ["base-path"]
    ~doc:"Resolve an existing account from this workspace before rendering its model identity.") in
  Cmd.v (Cmd.info "runtime-setup-render" ~doc:"Render a native runtime specification for local setup.")
    Term.(const (fun base_path spec_path -> Masc_cli_runtime_setup.render ~base_path ~spec_path) $ workspace $ spec)

let runtime_setup_inventory_cmd =
  Cmd.v (Cmd.info "runtime-setup-inventory" ~doc:"Read setup choices and their configuration revision together, from the server that holds the workspace and announces the port while there is one.")
    Term.(const (fun base_path port -> Masc_cli_runtime_setup.inventory ~base_path ~port)
      $ base_path $ port)

let runtime_setup_batch_cmd =
  let request = Arg.(required & opt (some string) None & info ["request"] ~doc:"Private setup selection JSON file.") in
  Cmd.v (Cmd.info "runtime-setup-batch" ~doc:"Validate and save the selected runtimes against their original revision.")
    Term.(const (fun base_path port request_path ->
        Masc_cli_runtime_setup.configure ~base_path ~port ~request_path)
      $ base_path $ port $ request)

let runtime_discover_models_cmd =
  let spec = Arg.(required & opt (some string) None & info ["spec"]
    ~doc:"Private JSON connection specification containing credential references, never raw secrets.") in
  let run path =
    let parsed = try Runtime_model_discovery.connection_of_json (Yojson.Safe.from_file path)
      with Sys_error _ | Yojson.Json_error _ -> Error Runtime_model_discovery.Invalid_connection in
    match parsed with
    | Error error -> prerr_endline (Runtime_model_discovery.error_message error); 1
    | Ok connection -> Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        match Runtime_model_discovery.discover ~sw ~net:(Eio.Stdenv.net env) connection with
        | Ok result -> print_endline (Yojson.Safe.to_string result); 0
        | Error error -> prerr_endline (Runtime_model_discovery.error_message error); 1)) in
  Cmd.v (Cmd.info "runtime-discover-models" ~doc:"Read account or server model metadata without creating a runtime.")
    Term.(const run $ spec)

let runtime_store_credential_cmd =
  let run () =
    if Unix.isatty Unix.stdin then (
      prerr_endline "Use the hidden API-key field in masc setup. This command accepts a private stdin pipe.";
      1)
    else
      match Runtime_setup_credentials.save ~secret:(In_channel.input_all stdin) () with
      | Error error -> prerr_endline (Runtime_setup_credentials.error_message error); 1
      | Ok pending ->
        let path = Runtime_setup_credentials.reference_path pending in
        (* The local setup caller owns the returned pending reference and
           removes it if no configuration transaction commits it. *)
        Runtime_setup_credentials.retain pending;
        print_endline (Yojson.Safe.to_string (`Assoc [
          "schema", `String "masc.private_credential_reference.v1";
          "credential_file", `String path]));
        0 in
  Cmd.v (Cmd.info "runtime-store-credential" ~doc:"Save an API key from a private stdin pipe for local setup.")
    Term.(const run $ const ())

let runtime_serving_context_cmd =
  let spec = Arg.(required & opt (some string) None & info ["spec"] ~doc:"Private connection JSON with credential references.") in
  let model = Arg.(required & opt (some string) None & info ["model"] ~doc:"Exact selected model ID.") in
  let load = Arg.(value & flag & info ["load"] ~doc:"Preload only the selected Ollama model before observing its running context.") in
  let run path model load =
    let connection = try Runtime_model_discovery.connection_of_json (Yojson.Safe.from_file path)
      with Sys_error _ | Yojson.Json_error _ -> Error Runtime_model_discovery.Invalid_connection in
    match connection with
    | Error error -> prerr_endline (Runtime_model_discovery.error_message error); 1
    | Ok connection -> Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        match Runtime_serving_context.observe ~sw ~net:(Eio.Stdenv.net env) connection ~model ~load with
        | Ok observation -> print_endline (Yojson.Safe.to_string observation); 0
        | Error error -> prerr_endline (Runtime_model_discovery.error_message error); 1)) in
  Cmd.v (Cmd.info "runtime-serving-context" ~doc:"Observe a selected Ollama or llama.cpp serving window with its protected credential.")
    Term.(const run $ spec $ model $ load)

let setup_validate_runtime base_path =
  let config_path = runtime_config_path_for_base_path base_path in
  let loaded = Runtime_model_catalog_boot.load_standalone_list ~config_path in
  match loaded with
  | Error message ->
    prerr_endline (Server_runtime_bootstrap.config_load_failure_diagnostic ~detail:message);
    1
  | Ok (runtimes, default, assignments, _, lanes) ->
    let selected =
      Option.bind
        (Runtime_verification.initial_runtime_id ~default_runtime_id:default.id
          ~assignments ~lanes ~keeper_name:"imp")
        (fun id -> List.find_opt (fun (runtime : Runtime_instance.t) -> String.equal runtime.id id) runtimes) in
    match selected with
    | None -> prerr_endline "imp's assigned runtime is unavailable. Choose a model in the installation wizard."; 1
    | Some runtime ->
      Printf.printf "Model connection: %s / %s\n%!" runtime.provider.display_name runtime.model.api_name;
      if not (Runtime_tool_support.declares_tools runtime) then (
        prerr_endline "This model has tool calling disabled. Select a tool-capable model in the installation wizard before starting imp."; 1)
      else
        match verify_runtime_execution ~base_path runtime runtime_verification_timeout_s with
        | Error reasons ->
          Printf.eprintf "%s %s\n%!" account_access_refused (String.concat "; " reasons);
          1
        | Ok result ->
        let code = Runtime_verification.exit_code result in
        match result.failure with
        | None when code = 0 -> print_endline (Masc_cli_setup.ok_line "Model response and harmless tool roundtrip verified."); 0
        | Some failure when Runtime_setup_batch.usage_limit failure ->
          (* The same rule as the setup save: the provider answered for the
             account and declined for its usage, so the connection stands.
             The detail carries the retry hint or the usage window's reopen
             time. *)
          Printf.eprintf "%s: the provider declined the check for the account's usage, so the model's response and tool path were not measured.\n%!"
            (Runtime_verification.failure_code failure);
          Option.iter (Printf.eprintf "  %s\n%!") (Runtime_verification.failure_detail failure);
          0
        | None | Some _ ->
          (match result.failure, runtime.provider.credentials with
           | Some (Runtime_verification.Unavailable (Missing_credential _)), Some (Runtime_schema.Env key) ->
             Printf.eprintf "Missing model credential: %s. Set this variable in the shell that starts MASC.\n" key
           | (Some (Runtime_verification.Unavailable (Runtime_verification.Missing_credential _)), Some (Runtime_schema.File _ | Runtime_schema.Inline _))
           | (Some (Runtime_verification.Unavailable (Runtime_verification.Missing_credential _)), None)
           | (Some (Runtime_verification.Unavailable (Runtime_verification.Unsupported_runtime | (Runtime_verification.Tools_not_declared | (Runtime_verification.Invalid_credential _ | (Runtime_verification.Invalid_configuration _ | (Runtime_verification.Client_not_authenticated _ | (Runtime_verification.Client_not_started _ | Runtime_verification.Account_not_authorized _))))))), _)
           | (Some (Runtime_verification.Timed_out | (Runtime_verification.Tool_not_called | (Runtime_verification.Tool_result_not_consumed | (Runtime_verification.Empty_response | (Runtime_verification.Model_unreported | (Runtime_verification.Rate_limited _ | (Runtime_verification.Quota_exhausted _ | (Runtime_verification.Provider_overloaded _ | (Runtime_verification.Provider_auth_refused _ | (Runtime_verification.Key_refused _ | (Runtime_verification.Provider_unreachable _ | (Runtime_verification.Model_not_found _ | Runtime_verification.Provider_rejected _)))))))))))), _)
           | (None, _) -> ());
          (* Name the cause: a refused key needs a new one, a missing model
             another choice, and the operator cannot tell them apart from the
             sentence below alone. *)
          Option.iter
            (fun failure ->
               Printf.eprintf "%s: %s\n%!"
                 (Runtime_verification.failure_code failure)
                 (Runtime_verification.failure_message failure);
               Option.iter
                 (Printf.eprintf "  %s\n%!")
                 (Runtime_verification.failure_detail failure))
            result.failure;
          prerr_endline "The selected model did not pass its real response/tool check. Run masc runtime-verify for details or choose another connection in the installer.";
          code

let ensure_local_operator_login ~base_path ~port =
  Masc_cli_owner_upgrade.with_http (fun _sw clock ->
    Masc_cli_owner_upgrade.ensure_local_operator_login ~clock ~base_path ~port)

let setup_cmd_exit base_path port no_tui sandbox_profile microvm_backend network_mode =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
  Masc_cli_setup.run_with_selection ~network_mode ~base_path ~port ~open_tui:(not no_tui)
    ~sandbox_profile ~microvm_backend
    (* A person running setup on a terminal makes the workspace the default for
       later commands; a scripted `setup --no-tui` does not change the machine's
       default. *)
    ~initialize:(fun () ->
      Masc_cli_init.init_for_setup ~base_path ~record_default:(stdio_is_a_terminal ()))
    ~validate_runtime:(fun () -> setup_validate_runtime base_path)
    ~prepare_image:(fun ~selection ~config_root ->
      let runtime = Masc.Sandbox_readiness.microvm_backend selection.Masc.Sandbox_readiness.backend in
      Masc_cli_sandbox_image.sandbox_image_ensure_exit ~config_root runtime)
    ~login:(fun () -> ensure_local_operator_login ~base_path ~port)
    ~resume_models:(fun ~expected_imp_directory ->
      Masc_cli_model_resume.run ~expected_imp_directory ~base_path ~port)
    ~start_keeper:(fun () ->
      keeper_lifecycle_post ~action:`Boot ~base_path ~host:Host_address.loopback_peer ~port
        ~keeper_name:"imp"
        ~declaration:(`Assoc ["name", `String "imp"]))

let setup_preflight_cmd =
  let info = Cmd.info "setup-preflight"
    ~doc:"Read existing Keeper and Goal state without initialization or writes." in
  Cmd.v info Term.(const Masc_cli_setup.preflight_cmd_exit $ base_path)

let runtime_resume_cmd =
  let run base_path port =
    Masc_cli_model_resume.run ~expected_imp_directory:None ~base_path ~port in
  Cmd.v (Cmd.info "runtime-resume" ~doc:"Apply saved model settings to this running workspace after sign-in.")
    Term.(const run $ base_path $ port)

let setup_server_cmd =
  let inspect base_path port = Masc_cli_owner_upgrade.inspect ~base_path ~port in
  Cmd.v (Cmd.info "setup-server" ~doc:"Inspect this setup port and offer an unused port without changing any server.")
    Term.(const inspect $ base_path $ port)

let setup_stop_owner_cmd =
  let expected_version = Arg.(required & opt (some string) None & info ["expected-version"] ~docv:"VERSION") in
  let stop base_path port expected_version =
    Masc_cli_owner_upgrade.stop ~base_path ~port ~expected_version
  in
  Cmd.v (Cmd.info "setup-stop-previous-owner" ~doc:"Gracefully stop the authenticated owner selected for workspace upgrade.")
    Term.(const stop $ base_path $ port $ expected_version)

let restart_cmd =
  let log_path =
    Arg.(value & opt (some string) None & info ["log"] ~docv:"FILE"
      ~doc:"Append the replacement server's output to $(docv). Defaults to a new \
            masc-start-<UTC time>.log under the workspace's .masc/logs.")
  in
  let accept_store_quarantine =
    Arg.(value & flag & info [ accept_store_quarantine_flag ]
      ~doc:"Start the replacement with this flag: its boot moves aside every file it cannot \
            decode in the stores boot refuses on, and those keepers start with empty stores. \
            Without it restart leaves the running server in place while such a file exists.")
  in
  let restart base_path port host log_path accept_store_quarantine =
    Masc_cli_restart.run ~base_path ~port ~host ~log_path ~accept_store_quarantine
  in
  Cmd.v (Cmd.info "restart"
    ~doc:"Ask this workspace's running server to stop gracefully, start the installed build \
          in its place in the background, and wait until it is ready. Nothing is forced down.")
    Term.(const restart $ base_path $ port $ host $ log_path $ accept_store_quarantine)

let stop_cmd =
  let stop base_path port = Masc_cli_stop.run ~base_path ~port in
  Cmd.v (Cmd.info "stop"
    ~doc:"Ask this workspace's running server to stop gracefully and wait until no process \
          holds the workspace. Nothing is forced down.")
    Term.(const stop $ base_path $ port)

let runtime_client_path_cmd =
  let client = Arg.(required & opt (some Masc_cli_client_path.client_arg) None & info ["client"]
    ~docv:"CLIENT" ~doc:"claude-code, codex or antigravity.") in
  let command = Arg.(value & opt (some string) None & info ["command"]
    ~docv:"COMMAND" ~doc:"The configured command; defaults to the client's own name.") in
  Cmd.v (Cmd.info "runtime-client-path"
    ~doc:"Print where an official client runs from, as the runtime will spawn it.")
    Term.(const (fun client command -> Masc_cli_client_path.run ~client ~command) $ client $ command)

let sandbox_catalog_cmd =
  let module Readiness = Masc.Sandbox_readiness in
  let backend =
    let choices = List.map (fun backend -> Readiness.backend_id backend, backend) Readiness.all in
    Arg.(value & opt (some (enum choices)) None
      & info ["backend"] ~docv:"BACKEND" ~doc:"Inspect only this sandbox backend.")
  in
  let inspect requested backend =
    (* The setup journey reads this catalog for the workspace doctor offered;
       both answer in Workspace_root's order. *)
    let base_path = selected_base_path requested in
    print_endline (Yojson.Safe.to_string
      (Readiness.inspect ~run:Readiness.system_runner ~base_path ~backend));
    0 in
  Cmd.v (Cmd.info "sandbox-catalog" ~doc:"Inspect sandbox choices and host prerequisites without changing settings.")
    Term.(const inspect $ run_base_path $ backend)

let dashboard_cmd =
  let doc = "Open this computer's dashboard in a browser, signed in as the local operator." in
  let man =
    [ `S Manpage.s_description
    ; `P
        "Turns the workspace's local operator key into a sign-in link that works once, for two \
         minutes, prints it and opens it. The server of the workspace must be running on this \
         computer. People on other computers sign in with an invitation instead."
    ]
  in
  let page =
    let choices = List.map (fun page -> Dashboard_page.name page, page) Dashboard_page.all in
    Arg.(value & opt (enum choices) Dashboard_page.Home
      & info ["page"] ~docv:"PAGE"
          ~doc:(Printf.sprintf "The dashboard page the link opens after sign-in: %s."
                  (Arg.doc_alts_enum choices)))
  in
  Cmd.v (Cmd.info "dashboard" ~doc ~man)
    Term.(const (fun base_path port page -> Masc_cli_dashboard.run ~base_path ~port ~page)
          $ base_path $ port $ page)

let doctor_cmd =
  let json = Arg.(value & flag & info ["json"]
    ~doc:"Print the shared read-only onboarding state as JSON.") in
  let inspect requested json =
    (* The setup journey asks doctor which workspace to offer, so doctor answers
       in the same order `masc start` boots in; a workspace cwd is found here. *)
    let state = Onboarding_status.inspect
        ~run:Masc.Sandbox_readiness.system_runner
        ~base_path:(selected_base_path requested) in
    print_endline (if json then Yojson.Safe.to_string (Onboarding_status.to_json state)
                   else Onboarding_status.to_text state);
    (* Reporting incomplete preparation is successful observation, never a
       claim that authentication, model calls or sandbox execution passed. *)
    0
  in
  Cmd.v (Cmd.info "doctor" ~doc:"Show workspace and imp preparation without starting models or changing files.")
    Term.(const inspect $ run_base_path $ json)

(* cmdliner cannot fail a flag on the value of another flag, so the pairing
   rule (a backend only means something under microvm) is checked here and
   reported as a usage error rather than being silently ignored. *)
let setup_sandbox_selection sandbox_profile microvm_backend =
  match sandbox_profile, microvm_backend with
  | None, Some _ ->
    `Error
      (false,
       "--microvm-backend requires --sandbox-profile microvm")
  | Some profile, backend ->
    (match Keeper_sandbox_config.sandbox_profile_of_string profile with
     | None ->
       `Error
         (false,
          Printf.sprintf "--sandbox-profile takes one of: %s"
            (String.concat ", " Keeper_sandbox_config.valid_sandbox_profile_strings))
     | Some Keeper_sandbox_config.Micro_vm ->
       (match backend with
        | None -> `Ok (Some Keeper_sandbox_config.Micro_vm, None)
        | Some raw ->
          (match Keeper_microvm_backend.of_string raw with
           | None ->
             `Error
               (false,
                Printf.sprintf "--microvm-backend takes one of: %s"
                  (String.concat ", " Keeper_microvm_backend.valid_strings))
           | Some backend -> `Ok (Some Keeper_sandbox_config.Micro_vm, Some backend)))
     | Some ((Keeper_sandbox_config.Docker | Keeper_sandbox_config.Remote_ssh) as profile) ->
       (match backend with
        | None -> `Ok (Some profile, None)
        | Some _ ->
          `Error (false, "--microvm-backend requires --sandbox-profile microvm")))
  | None, None -> `Ok (None, None)

let setup_cmd =
  let no_tui = Arg.(value & flag & info ["no-tui"]
    ~doc:"Prepare imp and leave the server running without opening the terminal UI.") in
  let sandbox_profile =
    let doc =
      Printf.sprintf
        "Sandbox imp runs its turns on (%s). Recorded in imp's keeper TOML, and          setup checks what that profile needs on this host. Omitted, setup uses          the profile imp already declares."
        (String.concat ", " Keeper_sandbox_config.valid_sandbox_profile_strings)
    in
    Arg.(value & opt (some string) None & info [ "sandbox-profile" ] ~docv:"PROFILE" ~doc)
  in
  let microvm_backend =
    let doc =
      Printf.sprintf
        "MicroVM runtime (%s), valid only with --sandbox-profile microvm."
        (String.concat ", " Keeper_microvm_backend.valid_strings)
    in
    Arg.(value & opt (some string) None & info [ "microvm-backend" ] ~docv:"BACKEND" ~doc)
  in
  let network_mode = Arg.(value & opt (some string) None & info ["network-mode"]
    ~doc:"Sandbox network mode: inherit, none, or policy where supported.") in
  let run base_path requested_port no_tui sandbox_profile microvm_backend network_mode =
    let network = match network_mode with
      | None -> Ok None
      | Some value -> (match Keeper_types_profile_sandbox.network_mode_of_string value with
        | Some mode -> Ok (Some mode)
        | None -> Error "Unknown sandbox network mode. Use masc sandbox-catalog to see supported choices.") in
    match network with
    | Error message -> `Error (false, message)
    | Ok network_mode ->
    match setup_sandbox_selection sandbox_profile microvm_backend with
    | `Error _ as error -> error
    | `Ok (profile, backend) ->
      if not no_tui && profile = None && backend = None && network_mode = None && stdio_is_a_terminal () then
        `Ok (Masc_cli_onboarding.run ~base_path ~port:requested_port ~resume:false ~sandbox_step:false)
      else
        match Workspace_root.resolve_current ~flag:base_path with
        | Ok workspace ->
          publish_workspace_root workspace;
          let path = workspace.Workspace_root.root in
          (match resolve_connection_port (Some path) requested_port with
           | Ok port -> `Ok (setup_cmd_exit path (Workspace_connection.to_int port) no_tui profile backend network_mode)
           | Error error -> `Error (false, Workspace_connection.error_message error))
        | Error error ->
          `Error (false, Workspace_root.error_message error
                         ^ "\nOr run masc setup in a terminal to choose one.")
  in
  Cmd.v
    (Cmd.info "setup"
       ~doc:"Prepare imp's sandbox, start imp, and open its workspace.")
    Term.(ret (const run $ run_base_path $ port_argument $ no_tui $ sandbox_profile $ microvm_backend $ network_mode))

let setup_gc () = Minor_heap.apply Minor_heap.Tuned

(* Internal elevation endpoint: no workspace, login, or model initialization. *)
let sandbox_install_apple_verified_cmd =
  let run argv = match argv with
    | [] -> Error ()
    | executable :: _ ->
      try
        let channel = Unix.open_process_args_in executable (Array.of_list argv) in
        let status = ref None in
        let output = Fun.protect
          ~finally:(fun () -> status := Some (Unix.close_process_in channel))
          (fun () -> In_channel.input_all channel) in
        (match !status with
         | Some (Unix.WEXITED 0) -> Ok output
         | Some (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | None -> Error ())
      with Unix.Unix_error _ | Sys_error _ -> Error () in
  let execute source sha256 size =
    match Masc.Apple_container_install.install_privileged ~run ~source ~sha256 ~size with
    | Ok () -> print_endline "Package installed. Sandbox service and guest execution still require verification."; Cmd.Exit.ok
    | Error error -> prerr_endline (Masc.Apple_container_install.error_message error); Cmd.Exit.some_error in
  let source = Arg.(required & opt (some string) None & info ["source"]) in
  let sha256 = Arg.(required & opt (some string) None & info ["sha256"]) in
  let size = Arg.(required & opt (some int) None & info ["size"]) in
  Cmd.v (Cmd.info "sandbox-install-apple-verified"
    ~doc:"Internal root-only installer for an explicitly selected Apple Container package.")
    Term.(const execute $ source $ sha256 $ size)

let sandbox_install_docker_verified_cmd =
  let source = Arg.(required & opt (some string) None & info ["source"] ~docv:"PATH") in
  let sha256 = Arg.(required & opt (some string) None & info ["sha256"] ~docv:"SHA256") in
  let size = Arg.(required & opt (some int) None & info ["size"] ~docv:"BYTES") in
  let run source sha256 size =
    match Masc.Docker_desktop_install.install_privileged ~run:Masc.Prerequisite_terminal_runner.capture ~source ~sha256 ~size with
    | Ok completion ->
      print_endline (Yojson.Safe.to_string (Masc.Docker_desktop_install.completion_to_json completion)); 0
    | Error error -> prerr_endline (Masc.Docker_desktop_install.error_message error); 1 in
  Cmd.v (Cmd.info "sandbox-install-docker-verified" ~doc:"Internal privileged installation of the selected verified Docker package.")
    Term.(const run $ source $ sha256 $ size)

let docker_account_access_cmd =
  let action = Arg.(value & opt (some string) None & info ["execute"] ~docv:"ACTION") in
  Cmd.v (Cmd.info "docker-account-access" ~doc:"Select ordinary-account Docker access or continue saved setup in a group session.")
    Term.(
      const
        (fun action base_path port ->
          match action with
          | None -> Masc_cli_docker_session.run ~action:None ~base_path ~port
          | Some raw ->
            (match Masc_cli_docker_session.action_of_id raw with
             | Some action ->
               Masc_cli_docker_session.run ~action:(Some action) ~base_path ~port
             | None -> Masc_cli_docker_session.fail_invalid_action ()))
        $ action $ run_base_path $ port)

let docker_session_resume_cmd =
  let base = base_path in
  let expected_uid = Arg.(required & opt (some int) None & info ["expected-uid"] ~docv:"UID") in
  Cmd.v (Cmd.info "docker-session-resume" ~doc:"Internal same-account continuation after Docker group selection.")
    Term.(const (fun base_path port expected_uid -> Masc_cli_docker_session.resume ~base_path ~port ~expected_uid) $ base $ port $ expected_uid)

let workspace_connection_cmd =
  let save = Arg.(value & flag & info ["save"] ~doc:"Save the explicitly selected desired port; this is not a readiness check.") in
  let run requested cli save =
    match resolve_connection_port requested cli with
    | Error error -> prerr_endline (Workspace_connection.error_message error); 1
    | Ok selected ->
      let base = selected_base_path requested in
      let saved = if not save then Ok () else match base,cli with
        | Some base_path,Some _ -> Workspace_connection.save ~base_path ~port:selected
        | _ -> Error Workspace_connection.Invalid_port in
      match saved with
      | Error error -> prerr_endline (Workspace_connection.error_message error); 1
      | Ok () -> print_endline (Yojson.Safe.to_string (`Assoc [
          "schema",`String "masc.workspace_connection.v1";
          "base_path",(match base with None -> `Null | Some path -> `String path);
          "port",`Int (Workspace_connection.to_int selected);"readiness",`String "not_checked"])); 0 in
  Cmd.v (Cmd.info "workspace-connection" ~doc:"Resolve or save this workspace's desired HTTP port.")
    Term.(const run $ run_base_path $ port_argument $ save)

let prerequisite_actions_cmd =
  let dependency = Arg.(required & pos 0 (some string) None & info [] ~docv:"DEPENDENCY") in
  let action = Arg.(value & opt (some string) None & info ["execute"]
    ~doc:"Execute this explicitly selected action from the current host catalog.") in
  Cmd.v (Cmd.info "prerequisite-actions" ~doc:"Show installation actions for a sandbox, official client, pdf-tools, presentation-tools, ego-browser, or searxng.")
    (* Resolved on demand: only presentation-tools and searxng are scoped to a workspace, and
       an operator installing Codex or Docker has not made one yet. Taking the
       resolving [base_path] term here refused every dependency with "no
       workspace" -- advice that does not install anything. *)
    Term.(const (fun base_path dependency action ->
      Masc_cli_prerequisites.run
        ~base_path:(fun () ->
          match Workspace_root.resolve_current ~flag:base_path with
          | Ok workspace ->
            publish_workspace_root workspace;
            workspace.Workspace_root.root
          | Error error -> prerr_endline (Workspace_root.error_message error); exit 1)
        ~dependency ~action)
      $ run_base_path $ dependency $ action)

let keeper_files_cmd =
  let keeper = Arg.(required & pos 0 (some string) None & info [] ~docv:"KEEPER" ~doc:"Keeper name.") in
  let run base_path keeper =
    match Masc.Keeper_host_exchange.prepare ~base_path ~keeper with
    | Ok room -> print_endline (Masc.Keeper_host_exchange.host_directory room); 0
    | Error reason -> prerr_endline (Masc.Keeper_host_exchange.error_message reason); 1 in
  Cmd.v (Cmd.info "keeper-files" ~doc:"Print the Keeper's private host exchange directory. Put files in to-keeper and collect them from from-keeper.")
    Term.(const run $ base_path $ keeper)

let inspect_file_cmd =
  let path = Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE"
    ~doc:"Original PDF, PPTX or MP4 to inspect completely without modifying the file.") in
  Cmd.v (Cmd.info "inspect-file"
    ~doc:"Inspect original media as JSON with rendered content. No LLM verdict or Task/Goal transition.")
    Term.(const (fun base_path path -> Masc_cli_inspect_file.run ~base_path ~path) $ base_path $ path)

let inspect_checkpoint_cmd =
  let workspace =
    let doc = "Workspace containing the Keeper checkpoint." in
    Arg.(required & opt (some dir) None & info ["base-path"] ~docv:"PATH" ~doc)
  in
  let keeper =
    let doc = "Keeper whose canonical checkpoint is inspected." in
    Arg.(required & opt (some string) None & info ["keeper"] ~docv:"NAME" ~doc)
  in
  Cmd.v
    (Cmd.info "inspect-checkpoint"
       ~doc:"Print a decoded canonical Keeper checkpoint, including conversation context, as JSON.")
    Term.(const (fun base_path keeper_name ->
      Masc_cli_checkpoint_inspect.run ~base_path ~keeper_name) $ workspace $ keeper)

let cmd =
  let doc =
    "MASC workspace: the fleet TUI on a terminal, the MCP server everywhere else"
  in
  let info = Cmd.info "masc" ~version:Build_version.current ~doc in
  Cmd.group
    ~default:
      Term.(const front_door_cmd_exit $ host_argument $ port_argument $ run_base_path $ accept_store_quarantine $ build_provenance_path $ build_provenance_sha256 $ build_provenance_device $ build_provenance_inode $ record_default_arg)
    info
    [ Masc_cli_init.init_cmd ~base_path
    ; keeper_files_cmd
    ; Masc_cli_storage.cmd ~base_path
    ; inspect_file_cmd
    ; inspect_checkpoint_cmd
    ; Masc_cli_fork_inspect.cmd
    ; Masc_cli_init.skills_refresh_cmd ~base_path
    ; start_cmd
    ; schema_observe_cmd
    ; login_cmd
    ; mcp_config_cmd
    ; runtime_default_set_cmd
    ; runtime_wizard_catalog_cmd
    ; runtime_probe_cmd
    ; runtime_token_sample_cmd
    ; runtime_token_sample_status_cmd
    ; runtime_verify_cmd
    ; Masc_cli_voice.voice_verify_cmd ~workspace_published:requested_workspace_published
    ; Masc_cli_voice.voice_render_cmd ~base_path ~port
    ; browser_lane_setup_cmd
    ; document_renderer_setup_cmd
    ; carried_addon_setup_cmd
    ; voice_local_setup_cmd
    ; web_search_setup_cmd
    ; config_cmd
    ; Masc_cli_model_catalog.runtime_model_list_cmd
    ; runtime_codex_models_cmd
    ; runtime_account_login_cmd
    ; runtime_setup_render_cmd
    ; runtime_setup_inventory_cmd
    ; runtime_setup_batch_cmd
    ; runtime_discover_models_cmd
    ; runtime_store_credential_cmd
    ; runtime_serving_context_cmd
    ; Masc_cli_model_catalog.runtime_model_info_cmd
    ; schedule_prune_cmd
    ; keeper_create_cmd
    ; keeper_github_cmd
    ; identity_cmd
    ; Masc_cli_sandbox_image.sandbox_image_cmd ~base_path
    ; sandbox_install_apple_verified_cmd
    ; sandbox_install_docker_verified_cmd
    ; docker_account_access_cmd
    ; docker_session_resume_cmd
    ; workspace_connection_cmd
    ; prerequisite_actions_cmd
    ; setup_cmd
    ; setup_preflight_cmd
    ; runtime_resume_cmd
    ; setup_server_cmd
    ; setup_stop_owner_cmd
    ; restart_cmd
    ; stop_cmd
    ; dashboard_cmd
    ; doctor_cmd
    ; sandbox_catalog_cmd
    ; runtime_client_path_cmd
    ; auth_cmd
    ; build_commit_cmd
    ]

let () =
  setup_gc ();
  exit (Cmd.eval' cmd)
