let log_result ((repo : Repo_manager_types.repository), result) =
  match result with
  | Error reason -> Log.Server.warn "repo_sync: %s failed: %s" repo.id reason
  | Ok Repo_sync.Already_current -> ()
  | Ok (Repo_sync.Advanced { onto; behind }) ->
    Log.Server.info
      "repo_sync: %s advanced %d commit(s) to origin/%s"
      repo.id behind (onto :> string)
  | Ok (Repo_sync.Skipped_dirty { staged; unstaged; conflicted }) ->
    Log.Server.warn
      "repo_sync: %s not advanced (dirty tree: staged=%d unstaged=%d conflicted=%d)"
      repo.id staged unstaged conflicted
  | Ok (Repo_sync.Skipped_not_on_default_branch { default; current }) ->
    Log.Server.warn
      "repo_sync: %s not advanced (checked out %s, default %s)"
      repo.id current (default :> string)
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
      let observed what run =
        Cancel_safe.observe
          ~on_exn:(fun exn ->
            Log.Server.error "repo_sync: %s failed: %s" what (Printexc.to_string exn))
          run
      in
      observed "reading the default branches" (fun () ->
        Repo_store.refresh_default_branches ~base_path
        |> Result.iter_error (Log.Server.warn "repo_sync: the default branches were not stored: %s"));
      while true do
        observed "iteration" (fun () -> sync_once ~clock ~base_path);
        Eio.Time.sleep clock
          (Env_config_runtime_services.Timeouts.repo_sync_interval_sec ())
      done)
;;
