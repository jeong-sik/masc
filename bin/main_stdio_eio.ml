[@@@warning "-32-69"]

module Mcp_eio = Masc.Mcp_server_eio
module Server_startup_state = Masc.Server_startup_state
module Shutdown_hooks = Masc.Shutdown_hooks
module Board_dispatch = Masc.Board_dispatch

open Cmdliner

let base_path =
  let doc =
    "Workspace root for MASC data. Runtime state lives under <base-path>/.masc; do not pass the .masc directory itself."
  in
  Arg.(value & opt (some string) None & info ["base-path"] ~docv:"PATH" ~doc)

let run_cmd cli_base_path =
  (* Capture the external client's credential before owner startup establishes
     any internal runtime credentials. It is never logged or substituted by
     a bootstrap/admin token. *)
  let stdio_auth_token = Sys.getenv_opt Env_config_core.client_token_env_key in
  Printexc.record_backtrace true;
  let workspace =
    Server_base_path_guard.exit_on_no_workspace
      (Server_base_path_guard.startup_root ~cli_base_path)
  in
  let normalized_base_path = workspace.Workspace_root.root in
  Unix.putenv
    Env_config_core.base_path_resolution_source_env_key
    (Workspace_root.source_label workspace.Workspace_root.source);
  (* Create an explicit missing workspace root, then freeze the canonical
     owner identity before the lease, environment, backend, or runtime sees it. *)
  Fs_compat.mkdir_p normalized_base_path;
  let base_path =
    match Server_base_path_guard.canonicalize_existing normalized_base_path with
    | Ok canonical -> canonical
    | Error error ->
      Printf.eprintf
        "%s\n"
        (Server_base_path_guard.format_canonicalization_error error);
      exit 1
  in
  Unix.putenv Env_config_core.base_path_env_key base_path;
  Workspace_utils_backend_setup.cache_resolved_base_path base_path;
  Eio_main.run @@ fun env ->
  Crypto_rng.ensure_default ();
  Eio_guard.enable ();
  Time_compat.set_clock (Eio.Stdenv.clock env);
  Server_session_switch.run @@ fun ~runtime_sw sw ->
  let clock, mono_clock, net, domain_mgr, proc_mgr, fs =
    Server_runtime_bootstrap.init_runtime_context env
  in
  let lease =
    match
      Server_startup_takeover.acquire_owner_lease
        (Host_config.host ()).base_path_lease_root base_path
    with
    | Server_startup_takeover.Base_path_acquired lease -> lease
    | Server_startup_takeover.Base_path_already_owned { owner; lock_path } ->
      Log.Server.error "stdio runtime cannot start: %s"
        (Server_startup_takeover.base_path_contention_message
           ~base_path ~lock_path owner);
      exit 1
    | Server_startup_takeover.Base_path_rejected rejection ->
      Log.Server.error
        "stdio runtime rejected BasePath %s: %s"
        base_path
        (Server_startup_takeover.base_path_lock_rejection_to_string rejection);
      exit 1
  in
  Eio.Switch.on_release sw (fun () ->
    Server_startup_takeover.release_base_path_lease lease);
  (* This process holds the workspace's writer lease until it exits and runs
     the Keepers under it, so it keeps the facts of the stores only the lease
     holder writes, as the HTTP server does. Without this every read of such
     a fact reads the store's files. *)
  (match Server_startup_takeover.keep_store_facts lease with
   | Server_startup_takeover.Store_facts_kept -> ()
   | Server_startup_takeover.Lease_not_held ->
     Log.Server.warn
       "store facts are read from the files each time: the BasePath lease just taken is not held");
  (* The stdio runtime opens a base path only after the
     same account mode judgment as the HTTP boot, right after the BasePath
     lease. MASC_ALLOW_ANONYMOUS_MUTATIONS configures the HTTP surface only;
     the stdio runtime never reads it, so it reports none. *)
  let config_dir = Env_config_core.masc_config_dir_opt () in
  let now_ms () = int_of_float (Eio.Time.now clock *. 1000.0) in
  let multi_account =
    match Authz_boot_mode_read.boot ~base_path ~config_dir ~anonymous_mutations:false with
    | Ok (Authz_boot_mode_read.Multi_account multi_account) ->
      (match Authz_activation.resume_initial_operator ~booted:multi_account ~now_ms with
       | Ok () -> multi_account
       | Error detail -> Log.Server.error "[FATAL] initial operator setup: %s" detail; exit 1)
    | Ok (Authz_boot_mode_read.Needs_auto_bootstrap _) ->
      let operator_keepers =
        match Server_accounts.preflight_operator_keepers ~base_path with
        | Ok names -> names
        | Error refusal ->
          Log.Server.error
            "[FATAL] the account mode refuses this stdio boot: %s"
            (Server_accounts.keeper_migration_refusal_to_string refusal);
          exit 1
      in
      (match
         Authz_activation.auto_bootstrap
           ~base_path
           ~config_dir
           ~external_store:None
           ~operator_keepers
           ~anonymous_mutations:false
           ~now_ms
       with
       | Error error ->
         Log.Server.error
           "[FATAL] the account mode refuses this stdio boot: %s"
           (Authz_activation.auto_bootstrap_error_to_string error);
         exit 1
       | Ok bootstrapped ->
         Log.Server.info
           "stdio auto-bootstrapped local operator workspace=%s enrolled_operator_keepers=%d"
           (Authz_types.Workspace_id.to_string bootstrapped.workspace_id)
           (List.length bootstrapped.operator_keepers);
         (match Authz_boot_mode_read.boot ~base_path ~config_dir ~anonymous_mutations:false with
          | Ok (Authz_boot_mode_read.Multi_account multi_account) -> multi_account
          | Ok (Authz_boot_mode_read.Needs_auto_bootstrap _) ->
            Log.Server.error
              "[FATAL] the account mode refuses this stdio boot: auto-bootstrap completed but workspace still reads as unbootstrapped";
            exit 1
          | Error (first, rest) ->
            Log.Server.error
              "[FATAL] the account mode refuses this stdio boot: %s"
              (String.concat "; " (first :: rest));
            exit 1))
    | Error (first, rest) ->
      Log.Server.error
        "[FATAL] the account mode refuses this stdio boot: %s"
        (String.concat "; " (first :: rest));
      exit 1
  in
  let zone =
    match
      Authz_zone.open_at_start ~changes:None
        ~now_ms
        ~log_path:(Authz_log.path_of_base_path ~base_path)
        ~store_path:(Authz_boot_mode_read.multi_account_external_store multi_account)
    with
    | Ok zone -> zone
    | Error error ->
      Log.Server.error
        "[FATAL] stdio authorization zone could not be opened: %s"
        (Authz_zone.open_error_to_string error);
      exit 1
  in
  (match Authz_zone.read zone with
   | Error uncertain ->
     Log.Server.error
       "[FATAL] stdio authorization zone cannot be trusted: %s"
       (Authz_zone.uncertain_to_string uncertain);
     exit 1
   | Ok trusted ->
     let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
     (match state.Authz_state.mode with
      | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) -> ()
      | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
        Log.Server.error
          "[FATAL] stdio authorization zone is not in Multi_account mode";
        exit 1));
  (match Server_accounts.validate_keepers_for_boot ~base_path with
   | Ok () -> ()
   | Error refusal ->
     Log.Server.error
       "[FATAL] stdio keeper boot validation failed: %s"
       (Server_accounts.refusal_to_string refusal);
     exit 1);
  (* Complete the system-thread inventory before cancellation can release the
     process lease or owner initialization can start original writers. *)
  let original_inventory_started = Unix.gettimeofday () in
  let original_inventory_elapsed () = max 0. (Unix.gettimeofday () -. original_inventory_started) in
  Eio.Cancel.protect (fun () ->
    match Masc.Lane_addon_original_body_inventory.run_at_startup ~base_path with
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
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  (* A CLI starts on an account only by the access the
     process published, and the boot above judged this one. *)
  let access =
    match
      Runtime_account_access.publish
        (Runtime_account_access.Multi_account
           { zone; base_path; now = (fun () -> Eio.Time.now clock) })
    with
    | Ok access -> access
    | Error error ->
      Log.Server.error
        "[FATAL] stdio owner initialization failed before MCP publication: %s"
        (Runtime_account_access.publish_error_to_string error);
      exit 1
  in
  let initialized =
    try
      Server_runtime_bootstrap.initialize_owner_state_blocking
        ~sw
        ~runtime_sw
        ~env
        ~access
        ~input_base_path:workspace.Workspace_root.requested
          (* The stdio runtime has no --accept-store-quarantine: a keeper store
             this build cannot decode makes it refuse, and the operator strips
             the file or starts the HTTP runtime with the flag. *)
        ~accept_store_quarantine:false
        ~clock
        ~mono_clock
        ~net
        ~domain_mgr
        ~proc_mgr
        ~fs
        ()
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Server_runtime_bootstrap.Owner_initialization_failed error ->
      Log.Server.error
        "[FATAL] stdio owner initialization failed before MCP publication: %s"
        (Server_runtime_bootstrap.owner_initialization_error_to_string error);
      exit 1
    | exn ->
      Log.Server.error
        "[FATAL] stdio owner initialization failed before MCP publication: %s"
        (Printexc.to_string exn);
      exit 1
  in
  let activated =
    try
      Server_runtime_bootstrap.activate_owner_state
       ~sw
       ~clock
        ~mono_clock
       ~net
       ~proc_mgr
       initialized
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Server_runtime_bootstrap.Owner_initialization_failed error ->
      Log.Server.error
        "[FATAL] stdio startup barrier failed before MCP publication: %s"
        (Server_runtime_bootstrap.owner_initialization_error_to_string error);
      exit 1
    | exn ->
      Log.Server.error
        "[FATAL] stdio Keeper runtime failed before MCP publication: %s"
        (Printexc.to_string exn);
      exit 1
  in
  let state = activated.Server_runtime_bootstrap.state in
  Server_slack_in_process_gateway.prepare_without_gateway ~state;
  (match Server_runtime_bootstrap.mark_owner_state_ready () with
   | Ok () -> ()
   | Error error ->
     Log.Server.error
       "[FATAL] stdio readiness publication failed before MCP publication: %s"
       (Server_runtime_bootstrap.owner_initialization_error_to_string error);
     exit 1);
  ignore
    (Server_runtime_bootstrap.start_post_ready_owner_lanes
       ~sw
       ~clock
       ~env
       ~access
       state);
  Fun.protect
    ~finally:(fun () ->
      Eio.Cancel.protect (fun () ->
        (try
           Eio.Time.with_timeout_exn clock 2.0 (fun () -> Board_dispatch.flush ())
         with
         | Eio.Time.Timeout ->
           Log.Misc.warn "shutdown: board flush timed out after 2.0s"
         | exn ->
           Log.Misc.warn
             "shutdown: board flush failed: %s"
             (Printexc.to_string exn));
        (try
           Eio.Time.with_timeout_exn clock 10.0 (fun () -> Shutdown_hooks.run_all ())
         with
         | Eio.Time.Timeout ->
           Log.Misc.warn "shutdown: hooks timed out after 10.0s"
         | exn ->
           Log.Misc.warn
             "shutdown: hooks failed: %s"
             (Printexc.to_string exn))))
    (fun () -> Mcp_eio.run_stdio ~zone ?auth_token:stdio_auth_token ~sw ~env state)

let cmd =
  let doc = "MASC MCP Server (stdio, Eio)" in
  let info = Cmd.info "masc-stdio" ~version:Build_version.current ~doc in
  Cmd.v info Term.(const run_cmd $ base_path)

let () = exit (Cmd.eval cmd)
