let log_result ((repo : Repo_manager_types.repository), result) =
  match result with
  | Error reason -> Log.Server.warn "repo_sync: %s failed: %s" repo.id reason
  | Ok Repo_sync.Already_current -> ()
  | Ok (Repo_sync.Advanced { behind }) ->
    Log.Server.info
      "repo_sync: %s advanced %d commit(s) to origin/%s"
      repo.id behind (repo.default_branch :> string)
  | Ok (Repo_sync.Skipped_dirty { staged; unstaged; conflicted }) ->
    Log.Server.warn
      "repo_sync: %s not advanced (dirty tree: staged=%d unstaged=%d conflicted=%d)"
      repo.id staged unstaged conflicted
  | Ok (Repo_sync.Skipped_not_on_default_branch { current }) ->
    Log.Server.warn
      "repo_sync: %s not advanced (checked out %s, default %s)"
      repo.id current (repo.default_branch :> string)
  | Ok (Repo_sync.Fast_forward_refused { behind; reason }) ->
    Log.Server.warn
      "repo_sync: %s is %d commit(s) behind but fast-forward was refused: %s"
      repo.id behind reason
  | Ok (Repo_sync.Advance_inspect_failed { reason }) ->
    Log.Server.warn "repo_sync: %s advance inspection failed: %s" repo.id reason
;;

let sync_once ~clock ~base_path =
  match Repo_sync.sync_all ~base_path ~now:(Int64.of_float (Eio.Time.now clock)) with
  | Error reason -> Log.Server.warn "repo_sync: sync_all failed: %s" reason
  | Ok results ->
    List.iter log_result results;
    let synced = List.filter (fun (_, result) -> Result.is_ok result) results in
    if synced <> []
    then Log.Server.info "repo_sync: synced %d repositories" (List.length synced)
;;

let start ~sw ~clock ~base_path =
  Server_bootstrap_loops_fiber.fork_logged_fiber
    ~sw
    ~on_error:(Server_bootstrap_loops_fiber.log_server_fiber_crash "repo_sync")
    (fun () ->
      while true do
        Cancel_safe.observe
          ~on_exn:(fun exn ->
            Log.Server.error "repo_sync: iteration failed: %s" (Printexc.to_string exn))
          (fun () -> sync_once ~clock ~base_path);
        Eio.Time.sleep clock
          (Env_config_runtime_services.Timeouts.repo_sync_interval_sec ())
      done)
;;
