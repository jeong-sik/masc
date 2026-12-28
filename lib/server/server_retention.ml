let archive_finished_tasks config ~days =
  let _, summary = Workspace.archive_terminal_tasks config ~days () in
  Log.Server.info "periodic task gc: retention=%dd: %s" days summary
;;

let prune_day_files ~base_path =
  let outcome = Server_runtime_startup_maintenance.prune_jsonl_at_resolved_window ~base_path in
  if outcome.pruned > 0
  then
    Log.Server.info
      "periodic JSONL prune: pruned %d day-files (retention=%dd)"
      outcome.pruned
      outcome.days
;;

let compaction_store_entries keepers_dir =
  match Unix.stat keepers_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> []
  | { Unix.st_kind =
        ( Unix.S_REG
        | Unix.S_CHR
        | Unix.S_BLK
        | Unix.S_LNK
        | Unix.S_FIFO
        | Unix.S_SOCK )
    ; _
    } -> []
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    let names = Sys.readdir keepers_dir in
    Array.sort String.compare names;
    Array.to_list names
    |> List.filter_map (fun entry ->
      match Filename.chop_suffix_opt ~suffix:Keeper_compaction.db_suffix entry with
      | None -> None
      | Some keeper_id ->
        if String.equal keeper_id ""
        then None
        else (
          let path = Filename.concat keepers_dir entry in
          match Unix.lstat path with
          | { Unix.st_kind = Unix.S_REG; _ } -> Some (keeper_id, Ok ())
          | { Unix.st_kind =
                ( Unix.S_DIR
                | Unix.S_CHR
                | Unix.S_BLK
                | Unix.S_LNK
                | Unix.S_FIFO
                | Unix.S_SOCK )
            ; _
            } -> None
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
          | exception Unix.Unix_error (code, fn, arg) ->
            Some
              ( keeper_id
              , Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)) )))
;;

let maintain_compaction_stores ~base_path =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let maintain keeper_id = function
    | Error detail ->
      Log.Keeper.warn
        ~keeper_name:keeper_id
        "compaction store upkeep skipped: %s"
        detail
    | Ok () ->
      (match Keeper_compaction.maintain ~keepers_dir ~keeper_id () with
       | Ok () -> ()
       | Error error ->
         Log.Keeper.warn
           ~keeper_name:keeper_id
           "compaction store upkeep failed: %s"
           (Keeper_compaction.store_error_to_string error))
  in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    compaction_store_entries keepers_dir)
  |> List.map (fun (keeper_id, entry_result) ->
    keeper_id, fun () -> maintain keeper_id entry_result)
  |> Server_bootstrap_loops_fiber.run_steps
       ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure "compaction store upkeep")
;;

let prune_external_activity ~base_path =
  let retention_days = Env_config_runtime_services.Maintenance.jsonl_retention_days () in
  match External_activity.prune ~base_path ~retention_days with
  | Ok 0 -> ()
  | Ok pruned ->
    Log.Server.info
      "external activity prune: pruned %d row(s) (retention=%dd)"
      pruned
      retention_days
  | Error External_activity.Unavailable ->
    Log.Server.error "external activity prune failed: store unavailable"
  | Error External_activity.Invalid_cursor ->
    Log.Server.error "external activity prune failed: invalid cursor"
;;

let prune_webhook_inbox (config : Workspace.config) =
  let retention_days = File_setting.(read webhook_retention_days) in
  match
    Lane_webhook_ingress_store.prune_settled ~config ~retention_days
      ~unread:(Patchbay_keeper_delivery.unread_webhooks ~base_path:config.base_path)
  with
  | Ok 0 -> ()
  | Ok pruned ->
    Log.Server.info
      "webhook inbox prune: pruned %d row(s) (retention=%dd)"
      pruned
      retention_days
  | Error error ->
    Log.Server.error
      "webhook inbox prune failed: %s"
      (Lane_webhook_ingress_store.error_to_string error)
;;

let sweep_checkpoint_objects ~base_path =
  match
    Keeper_checkpoint_object_sweep.run_periodic
      ~min_age_seconds:Masc_time_constants.hour
      ~runtime_root:(Workspace.backend_config_for base_path).Backend_types.base_path
      ~memory_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path)
  with
  | Ok { sessions; roots; kept; removed; removed_bytes; failures } ->
    if removed > 0 || failures <> []
    then
      Log.Server.info
        "periodic checkpoint object sweep: sessions=%d roots=%d kept=%d removed=%d bytes=%d failures=%d"
        sessions roots kept removed removed_bytes (List.length failures);
    List.iter (Log.Server.warn "periodic checkpoint object sweep: %s") failures
  | Error error ->
    Log.Server.warn
      "periodic checkpoint object sweep skipped: %s"
      (Keeper_checkpoint_object_sweep.error_to_string error)
;;
