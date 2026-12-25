(* See the interface. *)

module Build_identity = Masc.Build_identity
module Takeover = Server_startup_takeover
module Bootstrap = Server_runtime_bootstrap

type previous_owner =
  | Refuse_previous_owner
  | Wait_for_previous_owner

let initialize_served_identity () =
  let identity = Build_identity.current () in
  Masc.Installed_dashboard.initialize ~executable_path:identity.executable_path
    ~binary_commit:identity.binary_commit

(* The log sinks of the server are not up yet: the line goes to stderr. *)
let refuse ?(code = 1) message =
  Printf.eprintf "%s\n%!" message;
  exit code

let refuse_releasing lease ?code message =
  Takeover.release_base_path_lease lease;
  refuse ?code message

(* On macOS a descriptor numbered OPEN_MAX or above makes the scheduler's
   poll(2) fail with EINVAL and the server exit (#54638). Past the lowered
   limit an open fails with EMFILE in the operation that asked. Applied before
   the server opens anything it waits on. *)
let keep_descriptors_pollable () =
  match Nofile_poll_ceiling.apply () with
  | Nofile_poll_ceiling.No_poll_ceiling | Nofile_poll_ceiling.Within_poll_ceiling -> ()
  | Nofile_poll_ceiling.Lowered_to_poll_ceiling { previous_soft; ceiling } ->
    Log.Server.info
      "open-file soft limit lowered from %d to %d: poll(2) here refuses descriptor numbers at or above %d"
      previous_soft ceiling ceiling

let bind_address host =
  match Server_bootstrap_http.parse_bind_address host with
  | Ok address -> address
  | Error error ->
    refuse ("[FATAL] " ^ Server_bootstrap_http.bind_address_error_to_string error)

(* The workspace as it was chosen, and the one spelling of its root that the
   lease and every path of the server are built from. A named root that does
   not exist yet is created first. *)
let canonical_workspace ~cli_base_path =
  let workspace =
    Server_base_path_guard.exit_on_no_workspace
      (Server_base_path_guard.startup_root ~cli_base_path)
  in
  Fs_compat.mkdir_p workspace.Workspace_root.root;
  match Server_base_path_guard.canonicalize_existing workspace.root with
  | Ok base_path -> workspace, base_path
  | Error error -> refuse (Server_base_path_guard.format_canonicalization_error error)

let record_as_default (workspace : Workspace_root.t) ~base_path =
  match workspace.source with
  | Workspace_root.Recorded _ -> ()
  | Workspace_root.Flag | Workspace_root.Current_directory ->
    let not_recorded = Log.Server.warn "default workspace not recorded: %s" in
    (match Env_config.record_default_base_path base_path with
     | Env_config.Recorded _ -> ()
     | Env_config.No_record_location ->
       not_recorded
         "no absolute XDG_CONFIG_HOME and no HOME are set; pass --base-path to later commands"
     | Env_config.Refused_under_test ->
       not_recorded "a test executable does not write the operator's default"
     | Env_config.Record_failed { record; reason } ->
       not_recorded
         (Printf.sprintf "could not write %s (%s); pass --base-path to later commands"
            record reason)
     | Env_config.Not_a_workspace { path } ->
       not_recorded
         (Printf.sprintf "%s holds no .masc/config; pass --base-path to later commands" path))

let refuse_logged message =
  Log.legacy_stderr ~level:Log.Error ~module_name:"Server" ("[FATAL] " ^ message);
  exit 1

let announce_wait_for_previous_owner ~base_path owner =
  let recorded =
    match owner with
    | Takeover.Owner_this_process pid | Takeover.Owner_recorded pid ->
      Printf.sprintf "PID %d" pid
    | Takeover.Owner_unnamed -> "an unnamed process"
  in
  Log.legacy_stderr ~level:Log.Info ~module_name:"Server"
    (Printf.sprintf
       "Waiting for the previous owner of %s (the lease records %s) to exit. \
        Nothing is signalled from here; stopping this process ends the wait."
       base_path recorded)

let acquire_lease ~previous_owner base_path =
  let lease_root = (Host_config.host ()).base_path_lease_root in
  let acquired =
    match Takeover.lease_run_dir lease_root ~base_path, previous_owner with
    | Error rejection, (Refuse_previous_owner | Wait_for_previous_owner) ->
      Takeover.Base_path_rejected rejection
    | Ok run_dir, Refuse_previous_owner -> Takeover.acquire_base_path_lock ~run_dir base_path
    | Ok run_dir, Wait_for_previous_owner ->
      (match
         Takeover.acquire_base_path_lock_after_owner_exits ~run_dir
           ~on_wait:(announce_wait_for_previous_owner ~base_path) base_path
       with
       | Ok acquired -> acquired
       | Error (Takeover.Another_replacement_waits { waiter; waiter_path }) ->
         let named =
           match Takeover.base_path_owner_pid waiter with
           | Some pid -> Printf.sprintf "PID %d" pid
           | None -> "an unnamed process"
         in
         refuse_logged
           (Printf.sprintf
              "Another replacement (%s, %s) already waits for the previous owner of \
               %s; it starts once that owner exits. This process waits for nothing \
               and exits."
              named (Filename.quote waiter_path) base_path))
  in
  match acquired with
  | Takeover.Base_path_acquired lease -> lease
  | Takeover.Base_path_already_owned { owner; lock_path } ->
    refuse_logged (Takeover.base_path_contention_message ~base_path ~lock_path owner)
  | Takeover.Base_path_rejected rejection ->
    refuse_logged
      (Printf.sprintf "BasePath ownership boundary rejected %s: %s" base_path
         (Takeover.base_path_lock_rejection_to_string rejection))

(* This process holds the workspace's writer lease, so it keeps the facts of
   the stores only the lease holder writes. A process without the lease (the
   TUI, a command line tool) cannot say this and reads the files each time. *)
let keep_store_facts lease =
  match Takeover.keep_store_facts lease with
  | Takeover.Store_facts_kept -> ()
  | Takeover.Lease_not_held ->
    Log.Server.warn
      "store facts are read from the files each time: the BasePath lease just taken is not held"

(* OCaml read its event-directory environment before entering ML, so the
   default needs a same-process exec before any thread, sampler, or scheduler.
   The lease is handed to the image that follows instead of being released
   while that image takes it again. *)
let prepare_runtime_events ~lease base_path =
  match
    Masc_runtime_events.prepare_process ~base_path
      ~executable_path:Build_identity.resolved_executable_path ~argv:Sys.argv
      ~before_exec:(fun () -> Takeover.prepare_base_path_lease_exec_handoff lease)
  with
  | Ok () -> ()
  | Error error ->
    refuse_releasing lease
      (Masc_runtime_events.startup_error_to_string
         ~handoff_error_to_string:Takeover.base_path_lock_rejection_to_string error)
  | exception error ->
    let backtrace = Printexc.get_raw_backtrace () in
    Takeover.release_base_path_lease lease;
    Printexc.raise_with_backtrace error backtrace

let startup_shutdown_config () =
  match Masc.Shutdown.config_from_env_result () with
  | Ok config -> config
  | Error error ->
    Log.Server.error "[FATAL] Invalid shutdown configuration: %s"
      (Masc.Shutdown.config_error_to_string error);
    exit 1

let warn_when_masc_directory_was_named (workspace : Workspace_root.t) ~base_path =
  let requested = Env_config.strip_path_trailing_slashes (String.trim workspace.requested) in
  if String.equal (Filename.basename requested) Common.masc_dirname
  then
    Log.Server.warn
      "Normalizing --base-path from %s to %s because runtime base paths must point at the workspace root, not the .masc directory."
      workspace.requested base_path

(* The logs live beside the state they are about, in .masc/logs. No Eio loop
   runs here, so [Fs_compat.mkdir_p] takes its [Unix] path and a refused mkdir
   is a [Unix_error]. Left to escape, it would reach the command line parser,
   which exits 125 (#51246). The JSONL append and flush run on one OS thread,
   so a slow write() does not stop the domain that logs (#46410). *)
let start_file_log ~base_path =
  let log_dir =
    Filename.concat (Filename.concat base_path Common.masc_dirname) Common.logs_dirname
  in
  (match Fs_compat.mkdir_p log_dir with
   | () -> ()
   | exception Unix.Unix_error (error, call, path) ->
     refuse
       (Printf.sprintf "[FATAL] cannot create the log directory %s: %s (%s %s)" log_dir
          (Unix.error_message error) call path));
  (match Log.Ring.init_file_sink log_dir with
   | Ok () -> ()
   | Error error -> refuse ("[FATAL] " ^ Log.Ring.file_sink_error_to_string error));
  Log.Ring.start_writer ();
  Log.Ring.cleanup_old_files log_dir

let fatal_exception ~what exn =
  let backtrace = Printexc.get_backtrace () in
  Log.Server.error "[FATAL] %s: %s" what (Printexc.to_string exn);
  if backtrace <> "" then Log.Server.error "[FATAL] Backtrace:\n%s" backtrace;
  exit 1

(* The account mode is judged once per boot, with the lease held and the log
   sinks up, before anything that belongs to one kind of server has run.
   [Authz_boot_mode_read.boot] is to be called inside an Eio event loop (its
   interface), so the judgment runs in a loop of its own, which ends before
   the loop of the server. Only values leave it: no open file and no lock
   crosses to the loop of the server.

   A refusal and an exception both end the boot with a [FATAL] record and exit
   1. An exception left to escape from here would reach the command line
   parser, which prints it and exits 125 with no log record.

   The handlers of SIGTERM and SIGINT are installed inside the loop of the
   server. A signal that arrives before them ends the process by the default
   action. *)
let judge_account_mode ~lease ~base_path =
  match Eio_main.run (fun _env -> Bootstrap.judge ~lease ~base_path) with
  | Ok judged -> judged
  | Error refusal ->
    Log.Server.error "[FATAL] %s" (Bootstrap.judge_refusal_to_string refusal);
    exit 1
  | exception exn -> fatal_exception ~what:"The account mode judgment raised" exn

(* Runs under the held BasePath writer lease, before any engine or Keeper fiber
   can start, so no retention is between writing its file and committing the
   execution that names it. The server listens after it: a pass that can run
   beside Keepers belongs in the maintenance loop (the checkpoint object sweep
   is there), and a pass that can run beside the initialization belongs there
   (the sweep of Lane evidence, in [Server_runtime_bootstrap]).

   The cleanup is optional: an exception from it is logged, never a failed
   boot. *)
let sweep_retained_checkpoints (judged : Bootstrap.judged) =
  let module Sweep = Masc.Keeper_retained_checkpoint_sweep in
  let base_path = Authz_boot_mode_read.multi_account_base_path judged.booted in
  let runtime_root =
    (Masc.Workspace.backend_config_for base_path).Backend_types.base_path
  in
  match Sweep.run ~runtime_root with
  | exception exn ->
    Log.Server.warn "[Startup] retained checkpoint sweep raised: %s" (Printexc.to_string exn)
  | Error error ->
    Log.Server.warn "[Startup] retained checkpoint sweep skipped: %s"
      (Sweep.error_to_string error)
  | Ok { live_references; removed; removed_bytes; failures } ->
    Log.Server.info
      "[Startup] retained checkpoint sweep: removed=%d bytes=%d live_references=%d failures=%d"
      removed removed_bytes live_references (List.length failures);
    List.iter
      (fun failure -> Log.Server.warn "[Startup] retained checkpoint sweep: %s" failure)
      failures

(* Raised from the main fiber after the shutdown phases. Failing the session
   switch cancels every fiber left on it and waits for them; returning would
   leave non-daemon background fibers running and [Switch.run] waiting for
   them forever. *)
exception Graceful_shutdown

(* Failing the switch cancels in-flight fibers; a cancellable finalizer then
   raises [Cancelled] wrapped as [Fun.Finally_raised], which Eio combines with
   [Graceful_shutdown] into one [Eio.Exn.Multiple]. [is_benign_termination]
   unwraps that structure and asks only about the leaves (#25118). *)
let is_shutdown =
  Masc.Shutdown.is_benign_termination ~benign:(function
    | Graceful_shutdown | Eio.Cancel.Cancelled _ -> true
    | _ -> false)

(* A fatal server error must end the process. It crosses the teardown of the
   session switch, which waits for every fiber on it, the owner-initialization
   fiber included. When that fiber sits in a non-cancellable stretch, teardown
   outlives the error and the process keeps booting with its port held. The
   watchdog ends it. The deadline is the normal force budget plus five
   seconds: it bounds only an abnormal unwind, never a clean shutdown. *)
let fatal_unwind_slack_s = 5.0

let serve_until_fatal serve ~sw ~runtime_sw =
  try serve ~sw ~runtime_sw with
  | exn when not (is_shutdown exn) ->
    let backtrace = Printexc.get_raw_backtrace () in
    Log.Server.error "[main] the server stopped with an exception: %s" (Printexc.to_string exn);
    let (_ : Masc.Shutdown.watchdog) =
      Masc.Shutdown.start_process_deadline_watchdog_or_exit
        ~timeout_s:(Masc.Shutdown.default_config.force_timeout_s +. fatal_unwind_slack_s)
    in
    Printexc.raise_with_backtrace exn backtrace

let close_client_streams () =
  match Server_mcp_transport_http_conn.close_all_sse_connections () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Server.warn "shutdown: SSE close error: %s" (Printexc.to_string exn)

(* Service fibers attach to the session switch, which the end of the shutdown
   phases fails. Codec workers and the CPU pools belong to the outer runtime
   switch, so they remain available until every cancelled service has finished
   its cleanup. *)
let run_session ~shutdown ~clock serve =
  Server_session_switch.run (fun ~runtime_sw sw ->
    (* The profile folds its event stack only when something drains it. *)
    Server_diagnostics_memprof.run_drain_loop ~sw ~clock;
    Eio.Fiber.first
      (fun () -> serve_until_fatal serve ~sw ~runtime_sw)
      (fun () -> Masc_server_shutdown.run_when_signalled shutdown ~clock);
    close_client_streams ();
    Log.Server.info
      "MASC MCP: Server stopped, waiting for background fibers... [active conn: %d]"
      (Server_mcp_transport_http_conn.active_session_count ());
    raise Graceful_shutdown)

let run_session_to_its_end ~shutdown ~clock ~port serve =
  match run_session ~shutdown ~clock serve with
  | () -> ()
  | exception Graceful_shutdown ->
    Log.Server.info "MASC MCP: Background fibers finished, shutdown complete."
  | exception Eio.Cancel.Cancelled _ ->
    Log.Server.info "MASC MCP: Server cancelled, waiting for background fibers..."
  | exception exn when is_shutdown exn ->
    Log.Server.info
      "MASC MCP: Background fibers finished, shutdown complete (with benign in-flight cancellations)."
  | exception Unix.Unix_error (Unix.EADDRINUSE, _, _) ->
    Log.Server.error "[FATAL] Listener bind refused: port=%d errno=EADDRINUSE (%s)" port
      (Unix.error_message Unix.EADDRINUSE);
    exit 1
  | exception Unix.Unix_error (Unix.EACCES, _, _) ->
    Log.Server.error "[FATAL] Permission denied binding to port %d" port;
    exit 1
  | exception Out_of_memory -> refuse "[FATAL] Out_of_memory"
  | exception Stack_overflow -> refuse "[FATAL] Stack_overflow"
  | exception exn -> fatal_exception ~what:"Unhandled exception" exn

let dump_refused_frames_where_asked () =
  let module Diagnostic = Llm_provider.Complete_stream_diagnostic in
  match Sys.getenv_opt "MASC_WIRE_PARSE_DUMP" with
  | Some path when String.trim path <> "" ->
    Diagnostic.set_refused_frame_sink
      (Some (Diagnostic.append_refused_frame_to_path ~path:(String.trim path)))
  | Some _ | None -> ()

let run_inside_scheduler ~shutdown ~port serve env =
  let clock = Eio.Stdenv.clock env in
  Crypto_rng.ensure_default ();
  Eio_guard.enable ();
  Time_compat.set_clock clock;
  Masc_runtime_events.start_listener ();
  dump_refused_frames_where_asked ();
  Masc.Shutdown_hooks.register_sse_cleanup (fun () ->
    let closed = Masc.Sse.close_all_clients () in
    closed, Server_mcp_transport_http_conn.active_session_count ());
  Masc_server_shutdown.install_signal_handlers shutdown;
  run_session_to_its_end ~shutdown ~clock ~port (serve ~env);
  Masc_server_shutdown.disarm shutdown;
  Log.Server.info "MASC MCP: Shutdown complete."

(* [Eio_posix.Sched.clear_event_fd] in the locked eio 1.3 lets EINTR escape
   the scheduler loop, killing the server (#43225). The loop state is
   unrecoverable from the outside, so record the signal and process state,
   then exit. Every sampled field is scheduler-independent (atomics, a
   try-lock counter, module-init constants). *)
let exit_on_scheduler_eintr ~shutdown ~syscall =
  let backtrace = Printexc.get_backtrace () in
  let context : Masc.Server_scheduler_eintr.context =
    { pending_shutdown = Masc_server_shutdown.pending_signal shutdown
    ; uptime_s = Masc.Server_startup_state.elapsed_since_start ()
    ; mcp_sessions = Server_mcp_transport_http_conn.active_session_count ()
    ; ocaml_version = Sys.ocaml_version
    ; masc_version = Build_version.current
    ; git_commit = Build_identity.embedded_commit
    ; pid = Unix.getpid ()
    }
  in
  Log.Server.error "%s" (Masc.Server_scheduler_eintr.describe context ~syscall ~backtrace);
  exit 1

let run ?schema_observation ?(record_default = false)
      ?(previous_owner = Refuse_previous_owner) ~prepare_identity ~host ~port
      ~base_path:cli_base_path ~accept_store_quarantine () =
  Printexc.record_backtrace true;
  keep_descriptors_pollable ();
  (* Read before the workspace directory is created or its lease taken, so a
     host the socket cannot bind leaves nothing behind. *)
  let address = bind_address host in
  let workspace, base_path = canonical_workspace ~cli_base_path in
  let lease = acquire_lease ~previous_owner base_path in
  keep_store_facts lease;
  prepare_runtime_events ~lease base_path;
  (* In the process that serves, and still before any thread: only threads
     started after this get the priority. *)
  let thread_priority = Server_thread_priority.raise_all () in
  (match prepare_identity () with
   | Ok () -> ()
   | Error (message, code) -> refuse_releasing lease ~code message);
  (* From here on nothing depends on the directory the server was launched
     from, which may be a worktree removed while the server runs (#49545). *)
  (match Server_base_path_guard.enter base_path with
   | Ok () -> ()
   | Error message -> refuse_releasing lease message);
  Log.init_from_env ();
  let shutdown = Masc_server_shutdown.create ~startup_config:(startup_shutdown_config ()) in
  warn_when_masc_directory_was_named workspace ~base_path;
  Workspace_root.adopt workspace;
  Adopted_workspace.adopt base_path;
  start_file_log ~base_path;
  Server_thread_priority.log_outcome thread_priority;
  let judged = judge_account_mode ~lease ~base_path in
  (* With fd 2 on a pty, a full pty buffer blocks write(2) outside the
     scheduler and halts every Keeper (#20684), so the console is written from
     its own thread before any Keeper boots. It starts after the judgment: the
     mirror drains nothing at exit, and the line of a refused boot has to be on
     the console when the process exits. *)
  Console_sink.start ();
  sweep_retained_checkpoints judged;
  (* Only the server samples. Sampling starts before the scheduler so the
     executor pool, which the main domain spawns while sampling, shares the
     profile and the boot-time loads of the server are in the tables. The rate
     is a tenth of the one the OCaml manual reports as having no visible
     effect. GET /api/v1/diagnostics/memprof reads the tables. *)
  Alloc_profile.start ~sampling_rate:Alloc_profile.default_sampling_rate;
  let on_ready () = if record_default then record_as_default workspace ~base_path in
  let serve ~env ~sw ~runtime_sw =
    Bootstrap.run ~sw ~runtime_sw ~env ~address ~port ~judged
      ~input_base_path:workspace.requested ~on_ready ~accept_store_quarantine ()
  in
  let run_observed env =
    let run () = run_inside_scheduler ~shutdown ~port serve env in
    match schema_observation with
    | None -> run ()
    | Some (mode, directory) -> Masc_schema_observation_report.around ~mode ~directory run
  in
  match Eio_main.run run_observed with
  | () -> ()
  | exception Unix.Unix_error (Unix.EINTR, syscall, _) ->
    exit_on_scheduler_eintr ~shutdown ~syscall
