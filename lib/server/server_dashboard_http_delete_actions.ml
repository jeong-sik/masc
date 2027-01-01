(** Dashboard delete action handlers — board, tasks, agents.

    Extracted from server_routes_http_routes_dashboard.ml.
    Contains POST handler logic for /api/v1/dashboard/board/delete,
    /api/v1/dashboard/tasks/delete, /api/v1/dashboard/agents/purge.
    Keeper purge is durable and asynchronous; plain-agent purge remains an
    exact synchronous cleanup. *)

module Http = Http_server_eio


type agent_purge_cleanup_result =
  { agent_name : string
  ; workspace_unbound : bool
  }

type path_removal = Path_absent | Path_removed

type plain_agent_resolve_error =
  | Invalid_plain_agent_name of string
  | Plain_agent_artifact_read_failed of string

let invalid_request field =
  Printf.sprintf "invalid request: requires {\"%s\":\"...\"}" field
;;

let respond_error ?(status : Httpun.Status.t = `Bad_request) ~request reqd message =
  Http.Response.json_value ~status ~request
    (`Assoc [ ("ok", `Bool false); ("error", `String message) ])
    reqd
;;

let path_error operation path exn =
  Printf.sprintf "%s failed for %s: %s" operation path (Printexc.to_string exn)
;;

let lstat_path_blocking path =
  try Ok (Some (Unix.lstat path)) with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exn -> Error (path_error "lstat" path exn)
;;

let lstat_path path =
  try Eio_guard.run_in_systhread ~label:"dashboard-delete-lstat" (fun () -> lstat_path_blocking path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "systhread lstat" path exn)
;;

let unlink_path_blocking path =
  try
    Unix.unlink path;
    Ok Path_removed
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Path_absent
  | exn -> Error (path_error "unlink" path exn) (* cancel-guard-ok: Unix.unlink performs no Eio operation *)
;;

let rmdir_path_blocking path =
  try
    Unix.rmdir path;
    Ok Path_removed
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Path_absent
  | exn -> Error (path_error "rmdir" path exn) (* cancel-guard-ok: Unix.rmdir performs no Eio operation *)
;;

let rec remove_path_strict_blocking path =
  match lstat_path_blocking path with
  | Error _ as error -> error
  | Ok None -> Ok Path_absent
  | Ok (Some stat) ->
    (match stat.Unix.st_kind with
     | Unix.S_DIR ->
       (* The commands a Keeper ran leave folders without the write bit, such as
          a Go module cache, and nothing in one can be removed. When the chmod
          is refused, the removal below says what stays. *)
       if stat.Unix.st_perm land 0o700 <> 0o700
       then (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
       let entries =
         try Ok (Sys.readdir path |> Array.to_list |> List.sort String.compare) with
         | exn -> Error (path_error "readdir" path exn) (* cancel-guard-ok: Sys.readdir performs no Eio operation. *)
       in
       (match entries with
        | Error _ as error -> error
        | Ok entries ->
          let rec remove_entries = function
            | [] -> rmdir_path_blocking path
            | entry :: rest ->
              (match remove_path_strict_blocking (Filename.concat path entry) with
               | Error _ as error -> error
               | Ok (Path_absent | Path_removed) -> remove_entries rest)
          in
          remove_entries entries)
     | Unix.S_REG
     | Unix.S_LNK
     | Unix.S_CHR
     | Unix.S_BLK
     | Unix.S_FIFO
     | Unix.S_SOCK -> unlink_path_blocking path)
;;

let remove_path_strict path =
  try Eio_guard.run_in_systhread ~label:"dashboard-delete-remove" (fun () -> remove_path_strict_blocking path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "systhread recursive removal" path exn)
;;

let rec remove_paths_strict = function
  | [] -> Ok ()
  | path :: rest ->
    (match remove_path_strict path with
     | Error _ as error -> error
     | Ok outcome ->
       Log.Misc.debug
         "[dashboard_purge] artifact path=%s outcome=%s"
         path
         (match outcome with Path_absent -> "absent" | Path_removed -> "removed");
       remove_paths_strict rest)
;;

let validate_agent_alias alias =
  match Workspace.validate_agent_name alias with
  | Ok _ -> Ok alias
  | Error detail ->
    Error (Printf.sprintf "invalid exact agent purge owner %S: %s" alias detail)
;;

let keeper_purge_owner name =
  Keeper_id.Keeper_name.of_string name
  |> Result.map_error (Printf.sprintf "invalid exact Keeper purge owner %S: %s" name)
;;

let validate_keeper_agent_alias alias =
  Result.map Keeper_id.Keeper_name.to_string (keeper_purge_owner alias)
;;

let exact_agent_aliases ~validate_alias agent_names =
  let aliases =
    agent_names
    |> List.filter_map String_util.trim_nonempty
    |> List.sort_uniq String.compare
  in
  let rec validate acc = function
    | [] -> Ok (List.rev acc)
    | alias :: rest ->
      (match validate_alias alias with
       | Error _ as error -> error
       | Ok alias -> validate (alias :: acc) rest)
  in
  validate [] aliases
;;

let agent_file_path config agent_name =
  Filename.concat (Workspace.agents_dir config)
    (Workspace.safe_filename agent_name ^ ".json")
;;

(* [Workspace.safe_filename] folds case, so the agents [Foo] and [foo] have one
   record file. A record that names the other one is not this agent's, and one
   that cannot be read is taken for this agent's only when its file has this
   very name. *)
let agent_artifact_paths config agent_name =
  let record = agent_file_path config agent_name in
  let metrics = Metrics_store_eio.agent_metrics_dir config agent_name in
  match Workspace_utils.read_agent_if_present config record with
  | Ok (Some (agent : Masc_domain.agent)) when not (String.equal agent.name agent_name) ->
    Ok [ metrics ]
  | Ok (Some _ | None) -> Ok [ record; metrics ]
  | Error _ when String.equal (Workspace.safe_filename agent_name) agent_name ->
    Ok [ record; metrics ]
  | Error (Workspace_utils.Agent_fd_pressure exn) ->
    Error (path_error "read of the agent record" record exn)
  | Error (Workspace_utils.Agent_read_error detail) ->
    Error
      (Printf.sprintf
         "nothing was removed: %s may be the record of another agent and cannot be read: %s"
         record
         detail)
;;

let agents_artifact_paths config agent_names =
  List.fold_left
    (fun paths agent_name ->
       Result.bind paths (fun paths ->
         Result.map (List.rev_append paths) (agent_artifact_paths config agent_name)))
    (Ok [])
    agent_names
  |> Result.map (List.sort_uniq String.compare)
;;

let plain_agent_candidate_names requested_name =
  let trimmed = String.trim requested_name in
  [ trimmed ]
  |> List.filter (fun value -> value <> "")
;;

let plain_agent_artifacts_exist config agent_name =
  let rec any_path_exists = function
    | [] -> Ok false
    | path :: rest ->
      (match lstat_path path with
       | Error _ as error -> error
       | Ok (Some _) -> Ok true
       | Ok None -> any_path_exists rest)
  in
  Result.bind (agent_artifact_paths config agent_name) any_path_exists
;;

let resolve_plain_agent_target config requested_name =
  match
    exact_agent_aliases
      ~validate_alias:validate_agent_alias
      (plain_agent_candidate_names requested_name)
  with
  | Error detail -> Error (Invalid_plain_agent_name detail)
  | Ok [] -> Ok None
  | Ok (agent_name :: _) ->
    (match plain_agent_artifacts_exist config agent_name with
     | Error detail -> Error (Plain_agent_artifact_read_failed detail)
     | Ok true -> Ok (Some agent_name)
     | Ok false -> Ok None)
;;

let plain_agent_resolve_error_to_string = function
  | Invalid_plain_agent_name detail -> detail
  | Plain_agent_artifact_read_failed detail -> detail
;;

let plain_agent_resolve_status = function
  | Invalid_plain_agent_name _ -> `Bad_request
  | Plain_agent_artifact_read_failed _ -> `Internal_server_error
;;

let agent_purge_cleanup_result_to_json
    { agent_name
    ; workspace_unbound
    } =
  `Assoc
    [ ("agent_name", `String agent_name)
    ; ("workspace_unbound", `Bool workspace_unbound)
    ]
;;

let unbind_exact_workspace_agents config aliases =
  try
    let state = Workspace.read_state config in
    let unbound =
      List.filter
        (fun alias -> List.exists (String.equal alias) state.active_agents)
        aliases
    in
    if unbound <> []
    then
      ignore
        (Workspace.update_state config (fun current ->
           { current with
             active_agents =
               List.filter
                 (fun active -> not (List.exists (String.equal active) aliases))
                 current.active_agents
           }));
    Ok unbound
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "exact workspace agent unbind failed for [%s]: %s"
         (String.concat "," aliases)
         (Printexc.to_string exn))
;;

let purge_agent_filesystem_artifacts ~validate_alias config agent_names =
  let owned =
    Result.bind (exact_agent_aliases ~validate_alias agent_names) (fun aliases ->
      Result.map
        (fun filesystem_paths -> aliases, filesystem_paths)
        (agents_artifact_paths config aliases))
  in
  match owned with
  | Error _ as error -> error
  | Ok (aliases, filesystem_paths) ->
    (match unbind_exact_workspace_agents config aliases with
     | Error _ as error -> error
     | Ok unbound ->
       let cleanup_results =
         List.map
           (fun agent_name ->
              { agent_name
              ; workspace_unbound =
                  List.exists (String.equal agent_name) unbound
              })
           aliases
       in
       let removal = remove_paths_strict filesystem_paths in
       (* Reported once the records are gone or their removal has been
          attempted: the state list was already pruned above, so a reader
          has to be told either way, and one that woke before the removal
          could still see the rows and settle. *)
       Workspace_agent_record.report_roster_changed config;
       (match removal with
        | Error _ as error -> error
        | Ok () ->
          List.iter
            (fun result ->
               Log.Misc.info
                 "[agent_purge] exact owner=%s workspace_unbound=%b"
                 result.agent_name
                 result.workspace_unbound)
            cleanup_results;
          Ok cleanup_results))
;;

(* A purge removes these paths with all they hold. They are built from a
   [Keeper_id.Keeper_name.t], so a folder or a file of that very name is this
   Keeper's and holds nothing of others. A store that writes the name with
   [Workspace_utils_backend_setup.sanitize_namespace_segment] turns each dot
   into a hyphen and adds 16 digits of the name's digest: only a Keeper that
   was given that whole spelling as its name would have the same file. *)
let keeper_artifact_path config keeper artifact =
  let keeper_name = Keeper_id.Keeper_name.to_string keeper in
  let open Keeper_shutdown_types in
  match artifact with
  | Keeper_metrics_store_artifact ->
    Some (Keeper_types_support.keeper_metrics_dir config keeper_name)
  | Keeper_root_logs_artifact | Keeper_runtime_configuration_artifact -> None
  | Keeper_runtime_directory_artifact ->
    Some (Filename.concat (Keeper_fs.keeper_dir config) keeper_name)
  | Keeper_memory_current_artifact ->
    Some
      (Keeper_memory_os_current.path_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name)
  | Keeper_memory_source_current_artifact ->
    Some
      (Keeper_memory_source_current.path_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name)
  | Keeper_working_context_recall_artifact ->
    Some (Keeper_librarian_context_recall.path
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path
        ~base_path:config.Workspace.base_path) ~keeper_name)
  | Keeper_working_context_artifact ->
    Some (Keeper_librarian_context.path
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path
        ~base_path:config.Workspace.base_path) ~keeper_id:keeper_name)
  | Keeper_memory_log_artifact ->
    Some
      (Librarian_log_store.path_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name)
  | Keeper_memory_formation_archive_artifact ->
    Some
      (Librarian_formation_archive.directory_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name)
  | Keeper_memory_log_lock_artifact ->
    Some
      (Librarian_log_store.path_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name
       |> Fs_compat.private_jsonl_lock_path)
  | Keeper_memory_writer_lock_artifact ->
    Some
      (Librarian_writer.lock_path_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name)
  | Keeper_memory_events_artifact ->
    Some
      (Keeper_memory_os_events.path_for_keepers_dir
         ~keepers_dir:
           (Config_dir_resolver.keepers_dir_for_base_path
              ~base_path:config.Workspace.base_path)
         ~keeper_id:keeper_name)
  | Keeper_playground_bundles_artifact -> None
  | Keeper_configuration_artifact ->
    Some
      (Filename.concat
         (Config_dir_resolver.keepers_dir_for_base_path
            ~base_path:config.Workspace.base_path)
         (keeper_name ^ ".toml"))
  | Keeper_chat_store_artifact ->
    Some
      (Keeper_chat_store.chat_path
         ~base_dir:config.Workspace.base_path
         ~keeper_name)
  | Keeper_board_attention_candidates_artifact ->
    Some
      (Keeper_board_attention_candidate.ledger_path
         ~base_path:config.Workspace.base_path
         ~keeper_name)
  | Keeper_board_attention_partitions_artifact ->
    Some
      (Keeper_board_attention_partition.ledger_path
         ~base_path:config.Workspace.base_path
         ~keeper_name)
  | Keeper_path_store_artifact _
  | Keeper_private_client_folders_artifact
  | Keeper_tool_approval_artifact
  | Keeper_approval_rules_artifact
  | Keeper_identity_and_secrets_artifact
  | Agent_artifact_bundle _ -> None
;;

let keeper_playground_paths config keeper =
  Keeper_types_profile.all_sandbox_profiles
  |> List.map (fun profile ->
       Filename.concat
         config.Workspace.base_path
         (Keeper_sandbox.host_root_rel_of_profile
            profile
            (Keeper_id.Keeper_name.to_string keeper)))
  |> List.sort_uniq String.compare
;;

(* A SQLite database keeps its write-ahead log and shared-memory index beside
   it, or a rollback journal when it is not in WAL mode. *)
let sqlite_store_paths db_path =
  [ db_path; db_path ^ "-wal"; db_path ^ "-shm"; db_path ^ "-journal" ]
;;

let keeper_path_store_paths config keeper store =
  let keeper_name = Keeper_id.Keeper_name.to_string keeper in
  let base_path = config.Workspace.base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let open Keeper_shutdown_types in
  match store with
  | Tool_usage_file ->
    [ Keeper_registry_tool_usage_persistence.tool_usage_path ~base_path keeper_name ]
  | Memory_digest_file ->
    [ Keeper_memory_digest.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name ]
  | Memory_search_index ->
    sqlite_store_paths
      (Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:keeper_name)
  | Memory_archive_file ->
    [ Librarian_log_store.archive_path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name ]
  | Compaction_store ->
    sqlite_store_paths (Keeper_compaction.db_path ~keepers_dir ~keeper_id:keeper_name)
  | Ask_log -> [ Keeper_ask_store.log_path ~base_path ~keeper_name ]
  | External_attention_log ->
    [ Keeper_external_attention.attention_path ~base_path ~keeper_name ]
  | Chat_events_dir ->
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    let segment = Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name in
    [ Filename.concat (Filename.concat masc_dir Keeper_chat_event_log.events_dirname) segment ]
  | Turn_events_dir ->
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    let segment = Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name in
    [ Filename.concat (Filename.concat masc_dir Keeper_chat_event_log.turn_events_dirname) segment ]
  | Host_exchange_dir ->
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    [ Filename.concat (Filename.concat masc_dir Keeper_host_exchange.dirname) keeper_name ]
  | Volume_repairs_dir ->
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    let digest = Agent_core_sha256.hex keeper_name in
    [ Filename.concat
        (Filename.concat masc_dir Keeper_volume_repair.store_dirname)
        ("keeper-" ^ digest)
    ]
;;

(* Who the audit record of a revoked tool approval names when a purge revokes
   it. The colon keeps it from being a Keeper's name. *)
let keeper_purge_actor = "dashboard:keeper-purge"

(* A Keeper moved off [Auto] has a row in the gate file and an entry in the
   process registry, and turns read the registry. [set] takes both away and
   writes an audit record, so it is called only for a Keeper that has either:
   a purge that walks its list again writes no second record. A gate file
   that cannot be read stops the purge, because a row in it would come back
   at the next server start. *)
let revoke_tool_approval_override config keeper_name =
  let base_path = config.Workspace.base_path in
  let registry = Keeper_tool_approval_mode.shared () in
  let live =
    match Keeper_tool_approval_mode.resolve registry ~keeper_name with
    | Keeper_tool_approval_mode.Yolo -> true
    | Keeper_tool_approval_mode.Auto -> false
  in
  let revoke () =
    match
      Keeper_tool_approval_mode.set
        registry
        ~base_path
        ~actor:keeper_purge_actor
        ~keeper_name
        Keeper_tool_approval_mode.Auto
    with
    | Error detail -> Error detail
    | Ok Keeper_tool_approval_mode.Applied -> Ok ()
    | Ok (Keeper_tool_approval_mode.Applied_audit_failed detail) ->
      Log.Keeper.warn
        "dashboard Keeper purge revoked the tool approval override without an audit record: keeper=%s detail=%s"
        keeper_name
        detail;
      Ok ()
  in
  match Keeper_tool_approval_mode.keeper_overrides ~base_path with
  | Error _ -> revoke ()
  | Ok rows ->
    let stored =
      List.exists
        (fun (row : Keeper_tool_approval_mode.override_row) ->
           String.equal row.keeper_name keeper_name)
        rows
    in
    if stored || live then revoke () else Ok ()
;;

(* Every Keeper's exact Always Allowed rules share [gate/always-allowed.json].
   Remove only this Keeper's rules, keeping other Keepers' rules and every
   application receipt intact. An unreadable store stops the purge, because a
   rule inside it would keep authorizing a same-name successor. *)
let purge_keeper_approval_rules config keeper_name =
  let base_path = config.Workspace.base_path in
  match Keeper_approval_queue_rules.delete_rules_for_keeper ~base_path ~keeper_name () with
  | Error error ->
    Error (Keeper_approval_queue_rules_types.rule_store_error_to_string error)
  | Ok removed ->
    List.iter
      (fun (rule : Keeper_approval_queue_rules_types.approval_rule) ->
         let receipt =
           Keeper_approval.Audit.record_rule_deleted
             ~base_path
             ~deleted_by:keeper_purge_actor
             rule
         in
         (match receipt.Keeper_approval.Audit.write_result with
          | Ok () -> ()
          | Error failure ->
            Log.Keeper.warn
              "dashboard Keeper purge removed Always Allowed rule without an audit record: keeper=%s rule=%s detail=%s"
              keeper_name
              rule.id
              failure.Keeper_approval.Audit.detail);
         (match receipt.Keeper_approval.Audit.cleanup_failure with
          | None -> ()
          | Some failure ->
            Log.Keeper.warn
              "dashboard Keeper purge audit cleanup failed after removing Always Allowed rule: keeper=%s rule=%s detail=%s"
              keeper_name
              rule.id
              failure.Keeper_approval.Audit.detail))
      removed;
    if removed <> []
    then
      Log.Keeper.info
        "dashboard Keeper purge removed %d Always Allowed rule(s): keeper=%s"
        (List.length removed)
        keeper_name;
    Ok ()
;;

(* Attached external-service catalogs, OAuth client bindings, per-Keeper switch
   rows in [identity/disabled.json], and the workspace-scoped secret directory
   form one credential/tool bundle: leaving credentials or catalogs behind lets
   a same-name successor inherit external credentials or broken tools, and
   leaving [identity/disabled.json] rows behind makes a recreated Keeper inherit
   its predecessor's off-switch when re-attaching a service.
   Retiring the Keeper's OAuth pending scopes holds the per-workspace
   publication lock across the local directory removals so no in-flight
   callback, token renewal, or catalog refresh can land behind them.
   Switch rows are cleared only after local credentials and catalogs are gone
   (and outside the OAuth pending lock, since [with_file_lock_r] may yield on a
   distributed lease) so a failed directory removal never drops an operator's
   off-switch while tools remain on disk.
   Provider-side RFC 7009 token revocation is intentionally not attempted here
   because artifact purge has no clock and performs no network I/O. *)
let purge_keeper_identity_and_secrets config keeper =
  let keeper_name = Keeper_id.Keeper_name.to_string keeper in
  let base_path = config.Workspace.base_path in
  let catalogs_dir = Keeper_identity_tools.catalogs_dir ~base_path ~keeper_name in
  let clients_dir = Keeper_identity_tools.clients_dir ~base_path ~keeper_name in
  let secrets_dir = Keeper_secret_projection.secret_root ~base_path ~keeper_name in
  let uses_dir = Keeper_shared_login.uses_dir ~base_path ~keeper:keeper_name in
  let paths = [ secrets_dir; uses_dir; clients_dir; catalogs_dir ] in
  match
    Keeper_oauth_pending.retire_keeper
      (Keeper_oauth_pending.for_base_path base_path)
      ~keeper:keeper_name
      ~local_delete:(fun () ->
        Result.bind (Keeper_shared_login.end_moves_of ~base_path ~keeper:keeper_name) (fun () ->
          remove_paths_strict paths))
  with
  | Error _ as error -> error
  | Ok () ->
    (match
       Keeper_identity_switch.delete_rows_for_keeper
         config
         ~actor:keeper_purge_actor
         ~keeper_name
     with
     | Error _ as error -> error
     | Ok removed ->
       if removed <> []
       then
         Log.Keeper.info
           "dashboard Keeper purge removed %d identity switch row(s): keeper=%s"
           (List.length removed)
           keeper_name;
       Ok ())
;;

let purge_keeper_private_client_folders config keeper =
  let keeper_name = Keeper_id.Keeper_name.to_string keeper in
  let base_path = config.Workspace.base_path in
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    Error (Printf.sprintf "%s: %s" base_path (Unix.error_message error))
  | canonical_base ->
    Result.bind
      (Keeper_native_cwd.private_folders
         ~config_dir:(Env_config_core.masc_config_dir_opt ())
         ~canonical_base
         ~keeper_name)
      remove_paths_strict
;;

let path_is_absent_blocking path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | _ -> false
;;

let unlink_lock_if_unheld ~lock_path ~target_path =
  try
    Eio_guard.run_in_systhread ~label:"dashboard-delete-unlink-lock" (fun () ->
      match
        File_lock_eio.unlink_if_unheld
          ~lock_path
          ~target_absent:(fun () -> path_is_absent_blocking target_path)
      with
      | File_lock_eio.Stale_lock_removed -> Ok Path_removed
      | File_lock_eio.Stale_lock_already_absent -> Ok Path_absent
      | File_lock_eio.Stale_lock_kept_target_present ->
        Log.Keeper.debug
          "[dashboard_purge] kept lock because target exists path=%s"
          lock_path;
        Ok Path_absent
      | File_lock_eio.Stale_lock_kept_held ->
        Log.Keeper.debug
          "[dashboard_purge] kept lock because lock is held path=%s"
          lock_path;
        Ok Path_absent
      | File_lock_eio.Stale_lock_cleanup_failed detail ->
        Log.Keeper.warn
          "[dashboard_purge] lock cleanup failed path=%s: %s"
          lock_path
          detail;
        Error (Printf.sprintf "unlink lock failed for %s: %s" lock_path detail))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "systhread unlink lock" lock_path exn)
;;

let unlink_private_jsonl_lock_if_unheld ~data_path =
  try
    Eio_guard.run_in_systhread ~label:"dashboard-delete-unlink-jsonl-lock" (fun () ->
      match
        Fs_compat.unlink_private_jsonl_stable_lock_if_unheld
          ~data_path
          ~target_absent:(fun () -> path_is_absent_blocking data_path)
      with
      | Fs_compat.Private_jsonl_stale_lock_removed -> Ok Path_removed
      | Fs_compat.Private_jsonl_stale_lock_already_absent -> Ok Path_absent
      | Fs_compat.Private_jsonl_stale_lock_kept_target_present ->
        Log.Keeper.debug
          "[dashboard_purge] kept private jsonl lock because target exists path=%s"
          data_path;
        Ok Path_absent
      | Fs_compat.Private_jsonl_stale_lock_kept_held ->
        Log.Keeper.debug
          "[dashboard_purge] kept private jsonl lock because lock is held path=%s"
          data_path;
        Ok Path_absent
      | Fs_compat.Private_jsonl_stale_lock_cleanup_failed detail ->
        Log.Keeper.warn
          "[dashboard_purge] private jsonl lock cleanup failed path=%s: %s"
          data_path
          detail;
        Error (Printf.sprintf "unlink private jsonl lock failed for %s: %s" data_path detail))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "systhread unlink private jsonl lock" data_path exn)
;;

let rec unlink_private_jsonl_locks_if_unheld = function
  | [] -> Ok ()
  | data_path :: rest ->
    (match unlink_private_jsonl_lock_if_unheld ~data_path with
     | Error _ as error -> error
     | Ok outcome ->
       Log.Misc.debug
         "[dashboard_purge] private jsonl lock data_path=%s outcome=%s"
         data_path
         (match outcome with Path_absent -> "kept_or_absent" | Path_removed -> "removed");
       unlink_private_jsonl_locks_if_unheld rest)
;;

let ensure_manifest_lock_dir lock_path =
  let dir = Filename.dirname lock_path in
  try
    Fs_compat.mkdir_p (Filename.dirname dir);
    Eio_guard.run_in_systhread ~label:"dashboard-delete-ensure-lock-dir" (fun () ->
      (try Unix.mkdir dir 0o700 with
       | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      match Unix.stat dir with
      | { Unix.st_kind = Unix.S_DIR; _ } -> Ok ()
      | { Unix.st_kind =
            ( Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK
            | Unix.S_FIFO | Unix.S_SOCK )
        ; _
        } ->
        Error (Printf.sprintf "manifest lock directory is not a directory: %s" dir))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "ensure manifest lock directory" dir exn)
;;

let rec unlink_locks_if_unheld = function
  | [] -> Ok ()
  | lock_path :: rest ->
    let target_path =
      match Filename.chop_suffix_opt ~suffix:File_lock_eio.lock_suffix lock_path with
      | Some target -> target
      | None -> lock_path
    in
    (match unlink_lock_if_unheld ~lock_path ~target_path with
     | Error _ as error -> error
     | Ok outcome ->
       Log.Misc.debug
         "[dashboard_purge] lock path=%s outcome=%s"
         lock_path
         (match outcome with Path_absent -> "kept_or_absent" | Path_removed -> "removed");
       unlink_locks_if_unheld rest)
;;

(* Exact per-Keeper sidecars in [config/keepers/] that sit outside the
   typed artifact plan or are leftover locks/quarantine files. Matching is by
   exact [keeper_name ^ suffix] (or [Keeper_memory_os_current.rejected_base]
   against those exact bases), never by arbitrary prefix, because keeper names
   may contain dots (e.g. purging [foo] must never touch [foo.bar.*]).
   [<keeper>.toml.lock] is intentionally excluded here so each manifest lock
   holder unlinks it only via [File_lock_eio.unlink_if_unheld] after releasing
   the lock. *)
let keeper_config_sidecar_base_suffixes =
  [ Keeper_librarian_context.filename_suffix
  ; Keeper_librarian_context_recall.filename_suffix
  ; Keeper_memory_os_current_layout.suffix
  ; Keeper_memory_source_current.suffix
  ; Keeper_memory_os_events.suffix
  ; Librarian_log_store.suffix
  ; Librarian_log_store.archive_suffix
  ; Keeper_memory_digest.suffix
  ; Keeper_memory_search_index.db_suffix
  ; Keeper_compaction.db_suffix
  ; Keeper_canonical_turn_store.db_suffix
  ; ".memory-epoch.json"
  ; ".librarian-range-commit.json"
  ; ".turn-boundaries.jsonl"
  ]
;;

let keeper_config_sidecar_exact_suffixes =
  let lock = File_lock_eio.lock_suffix in
  let base_locks =
    List.map (fun suffix -> suffix ^ lock) keeper_config_sidecar_base_suffixes
  in
  Keeper_vision_tool.vision_store_suffix
  :: ".memory-epoch.json"
  :: ".librarian-range-commit.json"
  :: ".turn-boundaries.jsonl"
  :: ".memory-admission.json.lock"
  :: ".memory-os-aggregate.lock"
  :: Librarian_writer.lock_suffix
  :: base_locks
  |> List.sort_uniq String.compare
;;

let is_keeper_config_sidecar_entry ~keeper_name entry =
  let exact_names =
    List.map (fun suffix -> keeper_name ^ suffix) keeper_config_sidecar_exact_suffixes
  in
  let base_names =
    List.map (fun suffix -> keeper_name ^ suffix) keeper_config_sidecar_base_suffixes
  in
  if List.exists (String.equal entry) exact_names
  then true
  else (
    let candidate =
      match Filename.chop_suffix_opt ~suffix:File_lock_eio.lock_suffix entry with
      | Some base -> base
      | None -> entry
    in
    match Keeper_memory_os_current.rejected_base candidate with
    | Some base -> List.exists (String.equal base) base_names
    | None -> false)
;;

let list_dir_entries_or_empty ~label dir =
  try
    Eio_guard.run_in_systhread ~label (fun () ->
      match Unix.opendir dir with
      | handle ->
        Fun.protect
          ~finally:(fun () -> Unix.closedir handle)
          (fun () ->
             let rec read acc =
               match Unix.readdir handle with
               | "." | ".." -> read acc
               | name -> read (name :: acc)
               | exception End_of_file -> Ok (List.rev acc)
             in
             read [])
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok [])
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "readdir" dir exn)
;;

let cleanup_keeper_config_sidecars ~keepers_dir ~keeper =
  let keeper_name = Keeper_id.Keeper_name.to_string keeper in
  match list_dir_entries_or_empty ~label:"keeper-purge-config-sidecars" keepers_dir with
  | Error _ as error -> error
  | Ok entries ->
    let targets =
      entries
      |> List.filter (is_keeper_config_sidecar_entry ~keeper_name)
      |> List.sort_uniq String.compare
      |> List.map (Filename.concat keepers_dir)
    in
    let lock_targets, non_lock_targets =
      List.partition
        (fun path -> Filename.check_suffix path File_lock_eio.lock_suffix)
        targets
    in
    (match remove_paths_strict non_lock_targets with
     | Error _ as error -> error
     | Ok () -> unlink_locks_if_unheld lock_targets)
;;

let purge_keeper_root_logs config keeper =
  let keeper_name = Keeper_id.Keeper_name.to_string keeper in
  let root = Keeper_fs.keeper_dir config in
  let entries = list_dir_entries_or_empty ~label:"keeper-purge-log-inventory" root in
  let belongs_to_keeper basename =
    Keeper_runtime_root_entry.classify_basename basename
    |> List.exists (function
      | Keeper_runtime_root_entry.Keeper { keeper_name = owner;
          artifact = Decision_log; _ } ->
        String.equal owner keeper_name
      | Keeper { artifact = Metadata; _ } -> false)
  in
  let rec remove = function
    | [] -> Ok ()
    | basename :: rest when not (belongs_to_keeper basename) -> remove rest
    | basename :: rest ->
      let path = Filename.concat root basename in
      match lstat_path path with
      | Error _ as error -> error
      | Ok None -> remove rest
      | Ok (Some { Unix.st_kind = (Unix.S_REG | Unix.S_LNK); _ }) ->
        Fs_compat.invalidate_cached_writer path;
        (match remove_path_strict path with
         | Error _ as error -> error
         | Ok _ -> remove rest)
      | Ok (Some { Unix.st_kind = (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK); _ }) ->
        Error ("Keeper log path is not a file: " ^ path)
  in
  Result.bind entries remove
;;

let unlink_path path =
  try Eio_guard.run_in_systhread ~label:"dashboard-delete-unlink" (fun () -> unlink_path_blocking path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (path_error "systhread unlink" path exn)
;;

(* The key pair and pinned host keys of an entry that is leaving the registry
   go with it when they are that entry's own. This runs before the registry
   changes. A file that cannot be unlinked ends the release there: the entry
   then stays declared, with the files not yet reached, and the Keeper's
   removal goes on. A file already gone is not an error. The connections a
   key opened end after its file has gone, so that no command opens another
   in between. *)
let release_endpoint_credentials config ~keeper_name (endpoint : Exec_ssh_endpoint.t) ~remaining =
  let say detail =
    Log.Keeper.info "Keeper runtime configuration cleanup: keeper=%s endpoint=%s %s"
      keeper_name endpoint.name detail
  in
  let rec release = function
    | [] -> Ok ()
    | Keeper_sandbox_ssh.Credential_dedicated path :: rest ->
      (match unlink_path path with
       | Error _ as error -> error
       | Ok outcome ->
         (match outcome with
          | Path_removed -> say (Printf.sprintf "removed %s" path)
          | Path_absent -> ());
         Keeper_sandbox_ssh.end_connections_with_key path;
         release rest)
    | Keeper_sandbox_ssh.Credential_kept { path; reason } :: rest ->
      say
        (Printf.sprintf "kept %s: %s" path
           (Keeper_sandbox_ssh.credential_kept_to_string reason));
      release rest
  in
  match
    Keeper_sandbox_ssh.endpoint_credential_files
      ~base_path:config.Workspace.base_path endpoint ~remaining
  with
  | Error _ as error -> error
  | Ok files -> release files
;;

(* What the purge did with the Keeper's SSH endpoint, and why when it stayed.
   The operation record carries no field for it, so this line is where an
   operator reads it. *)
let log_keeper_endpoint_outcome ~keeper_name claim removal =
  let say detail =
    Log.Keeper.info "Keeper runtime configuration cleanup: keeper=%s %s" keeper_name detail
  in
  match claim with
  | Keeper_sandbox_ssh.No_endpoint_named -> ()
  | Keeper_sandbox_ssh.Own_declaration_unread unread ->
    say
      (Printf.sprintf
         "no endpoint removed: the Keeper's declaration does not read (%s)"
         unread)
  | Keeper_sandbox_ssh.Endpoint_also_named_by { endpoint; keeper } ->
    say (Printf.sprintf "kept endpoint %s: Keeper %s also names it" endpoint keeper)
  | Keeper_sandbox_ssh.Endpoint_maybe_named_by { endpoint; keeper; unread } ->
    say
      (Printf.sprintf
         "kept endpoint %s: the declaration of Keeper %s does not read and may name it (%s)"
         endpoint
         keeper
         unread)
  | Keeper_sandbox_ssh.Endpoint_named_alone _ ->
    (match removal with
     (* The entry and what is left of its files now wait for a person. *)
     | Runtime_config_projection.Keeper_endpoint_not_released _ ->
       Log.Keeper.warn "Keeper runtime configuration cleanup: keeper=%s %s" keeper_name
         (Runtime_keeper_assignment.keeper_endpoint_removal_to_string removal)
     | Runtime_config_projection.Keeper_endpoint_not_named
     | Runtime_config_projection.Keeper_endpoint_undeclared _
     | Runtime_config_projection.Keeper_endpoint_removed _
     | Runtime_config_projection.Keeper_endpoint_kept _ -> say (Runtime_keeper_assignment.keeper_endpoint_removal_to_string removal))
;;

let purge_keeper_artifacts config ~keeper_name ~remove_configuration context =
  match keeper_purge_owner keeper_name with
  | Error _ as error -> error
  | Ok keeper ->
  let open Keeper_shutdown_types in
  (* The Librarian lane is the server's and outlives the Keeper, so a unit for
     this Keeper may still be running whichever operation asks for the purge
     (dashboard purge completion, configuration removal). It is cancelled and
     waited for before any file goes, or it could append to the Memory commit
     log after the purge deleted it (RFC librarian-lifecycle section 8).
     [request_cancel] only accepts a request from the lane's owner domain. *)
  let remove_artifacts () =
    Keeper_request_start.forget ~config ~keeper_name;
    Keeper_acp_host.evict_keeper_for_workspace
      ~base_path:config.Workspace.base_path
      ~keeper_name;
    let artifacts =
      Keeper_shutdown_types.dashboard_purge_artifact_plan
        ~keeper_name:keeper_name
        context
    in
    let rec remove = function
      | [] -> Ok ()
      | Keeper_configuration_artifact :: rest when not remove_configuration -> remove rest
      | Keeper_runtime_configuration_artifact :: rest ->
        (* The declarations are read inside the runtime.toml write lock, so
           a Keeper save in flight ([Keeper_turn_up_config_persistence] holds
           the same lock across its declaration write) is seen whole or not
           yet. That save checks the endpoint name before it takes the lock,
           and one writer holds no runtime.toml lock for a declaration: the
           config editor, for a patch that leaves the assignment alone. So a
           declaration written beside this step can
           still name the endpoint removed here. That Keeper then names an
           undeclared endpoint, which the config editor can already write and
           dispatch refuses as [remote_ssh_endpoint_unknown].

           They are read before this Keeper's own declaration goes: the plan
           removes it after this step, and configuration removal after the
           whole plan. *)
        let remove_from_runtime_config transaction =
          let claim =
            Keeper_sandbox_ssh.own_endpoint_claim
              ~base_path:config.Workspace.base_path ~keeper_name
          in
          let own_endpoint =
            match claim with
            | Keeper_sandbox_ssh.Endpoint_named_alone endpoint -> Some endpoint
            | Keeper_sandbox_ssh.No_endpoint_named
            | Keeper_sandbox_ssh.Own_declaration_unread _
            | Keeper_sandbox_ssh.Endpoint_also_named_by _
            | Keeper_sandbox_ssh.Endpoint_maybe_named_by _ -> None
          in
          ( claim
          , Runtime_keeper_assignment.commit_keeper_removal
              ~own_endpoint
              ~release_endpoint:(release_endpoint_credentials config ~keeper_name)
              transaction )
        in
        (match Runtime_config_file.with_keeper_assignment_transaction
          ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:config.Workspace.base_path)
          ~keeper_name:keeper_name remove_from_runtime_config with
         | Error _ as error -> error
         | Ok receipt ->
           List.iter (fun warning -> Log.Keeper.warn "Keeper runtime configuration cleanup: %s"
             (Yojson.Safe.to_string (Runtime_config_projection.config_lock_warning_to_yojson warning))) receipt.warnings;
           let claim, removal = receipt.value in
           (match removal with
            | Error _ as error -> error
            | Ok removal ->
              log_keeper_endpoint_outcome ~keeper_name claim removal.Runtime_config_projection.endpoint_removal;
              remove rest))
      | Keeper_root_logs_artifact :: rest ->
        (match purge_keeper_root_logs config keeper with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Agent_artifact_bundle aliases :: rest ->
        (match
           purge_agent_filesystem_artifacts
             ~validate_alias:validate_keeper_agent_alias
             config
             aliases
         with
         | Error _ as error -> error
         | Ok _ -> remove rest)
      | Keeper_playground_bundles_artifact :: rest ->
        (match
           remove_paths_strict
             (keeper_playground_paths config keeper)
         with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Keeper_board_attention_candidates_artifact :: rest ->
        (match Keeper_board_attention_candidate.purge
           ~base_path:config.Workspace.base_path ~keeper_name with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Keeper_board_attention_partitions_artifact :: rest ->
        (match Keeper_board_attention_partition.purge
           ~base_path:config.Workspace.base_path ~keeper_name with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Keeper_path_store_artifact store :: rest ->
        let paths = keeper_path_store_paths config keeper store in
        (match remove_paths_strict paths with
         | Error _ as error -> error
         | Ok () ->
           let lock_result =
             match store with
             | Ask_log | External_attention_log ->
               unlink_private_jsonl_locks_if_unheld paths
             | Tool_usage_file
             | Memory_digest_file
             | Memory_search_index
             | Memory_archive_file
             | Compaction_store
             | Chat_events_dir
             | Turn_events_dir
             | Host_exchange_dir
             | Volume_repairs_dir -> Ok ()
           in
           (match lock_result with
            | Error _ as error -> error
            | Ok () -> remove rest))
      | Keeper_private_client_folders_artifact :: rest ->
        (match purge_keeper_private_client_folders config keeper with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Keeper_tool_approval_artifact :: rest ->
        (match revoke_tool_approval_override config keeper_name with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Keeper_approval_rules_artifact :: rest ->
        (match purge_keeper_approval_rules config keeper_name with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | Keeper_identity_and_secrets_artifact :: rest ->
        (match purge_keeper_identity_and_secrets config keeper with
         | Error _ as error -> error
         | Ok () -> remove rest)
      | (( Keeper_metrics_store_artifact
         | Keeper_runtime_directory_artifact
         | Keeper_memory_current_artifact
         | Keeper_memory_source_current_artifact
         | Keeper_working_context_recall_artifact
         | Keeper_working_context_artifact
         | Keeper_memory_log_artifact
         | Keeper_memory_formation_archive_artifact
         | Keeper_memory_log_lock_artifact
         | Keeper_memory_writer_lock_artifact
         | Keeper_memory_events_artifact
         | Keeper_configuration_artifact
         | Keeper_chat_store_artifact ) as artifact) :: rest ->
        (match keeper_artifact_path config keeper artifact with
         | None ->
           Error "dashboard Keeper purge artifact plan lost its typed projection"
         | Some path ->
           (match artifact with
            | Keeper_metrics_store_artifact ->
              Dated_jsonl.close
                (Keeper_types_support.keeper_metrics_store
                   config
                   keeper_name)
            | Keeper_root_logs_artifact
            | Keeper_runtime_directory_artifact
            | Keeper_memory_current_artifact
            | Keeper_memory_source_current_artifact
            | Keeper_working_context_recall_artifact
            | Keeper_working_context_artifact
            | Keeper_memory_log_artifact
            | Keeper_memory_formation_archive_artifact
            | Keeper_memory_log_lock_artifact
            | Keeper_memory_writer_lock_artifact
            | Keeper_memory_events_artifact
            | Keeper_playground_bundles_artifact
            | Keeper_runtime_configuration_artifact
            | Keeper_configuration_artifact
            | Keeper_chat_store_artifact
            | Keeper_board_attention_candidates_artifact
            | Keeper_board_attention_partitions_artifact
            | Keeper_path_store_artifact _
            | Keeper_private_client_folders_artifact
            | Keeper_tool_approval_artifact
            | Keeper_approval_rules_artifact
            | Keeper_identity_and_secrets_artifact
            | Agent_artifact_bundle _ -> ());
           (match (match artifact with
             | Keeper_configuration_artifact ->
               let lock_path = path ^ File_lock_eio.lock_suffix in
               (match ensure_manifest_lock_dir lock_path with
                | Error _ as error -> error
                | Ok () ->
                  (match
                     Runtime_config_file.with_manifest_config_lock ~manifest_path:path
                       ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path
                         ~base_path:config.Workspace.base_path)
                       (fun () -> remove_path_strict path)
                   with
                   | Error _ as error -> error
                   | Ok outcome ->
                     (* Notify roster change as soon as the manifest is gone so a
                        retryable lockfile unlink error never suppresses it. *)
                     (match outcome with
                      | Path_removed -> Keeper_row_broadcast.roster_changed ()
                      | Path_absent -> ());
                     Result.map (fun _ -> outcome)
                       (unlink_lock_if_unheld ~lock_path ~target_path:path)))
             | Keeper_chat_store_artifact ->
               (match
                  Keeper_discord_passive_inbox.purge ~base_path:config.Workspace.base_path
                    ~keeper_name ~remove_transcript:(fun () ->
                      Fun.protect
                        ~finally:(fun () -> Keeper_world_observation_message_scope.forget path)
                        (fun () ->
                          Keeper_chat_store.purge_transcript path ~remove:remove_path_strict))
                with
                | Error _ as error -> error
                | Ok outcome ->
                  Result.map (fun _ -> outcome)
                    (unlink_private_jsonl_lock_if_unheld ~data_path:path))
             | Keeper_metrics_store_artifact | Keeper_root_logs_artifact
             | Keeper_runtime_directory_artifact | Keeper_memory_current_artifact
             | Keeper_memory_source_current_artifact | Keeper_working_context_recall_artifact
             | Keeper_working_context_artifact
             | Keeper_memory_log_artifact
             | Keeper_memory_formation_archive_artifact
             | Keeper_memory_log_lock_artifact
             | Keeper_memory_writer_lock_artifact
             | Keeper_memory_events_artifact | Keeper_playground_bundles_artifact
             | Keeper_runtime_configuration_artifact
             | Keeper_board_attention_candidates_artifact
             | Keeper_board_attention_partitions_artifact
             | Keeper_path_store_artifact _
             | Keeper_private_client_folders_artifact
             | Keeper_tool_approval_artifact
             | Keeper_approval_rules_artifact
             | Keeper_identity_and_secrets_artifact
             | Agent_artifact_bundle _ -> remove_path_strict path) with
            | Error _ as error -> error
            | Ok outcome ->
              (match artifact with
               | Keeper_runtime_directory_artifact ->
                 Keeper_fs.invalidate_dir path
               | Keeper_configuration_artifact ->
                 (* Broadcast already fired right after manifest removal,
                    before releasing and unlinking the manifest lockfile. *)
                 ()
               | Keeper_metrics_store_artifact
               | Keeper_root_logs_artifact
               | Keeper_memory_current_artifact
               | Keeper_memory_source_current_artifact
               | Keeper_working_context_recall_artifact
               | Keeper_working_context_artifact
               | Keeper_memory_log_artifact
               | Keeper_memory_formation_archive_artifact
               | Keeper_memory_log_lock_artifact
               | Keeper_memory_writer_lock_artifact
               | Keeper_memory_events_artifact
               | Keeper_playground_bundles_artifact
               | Keeper_runtime_configuration_artifact
               | Keeper_chat_store_artifact
               | Keeper_board_attention_candidates_artifact
               | Keeper_board_attention_partitions_artifact
               | Keeper_path_store_artifact _
               | Keeper_private_client_folders_artifact
               | Keeper_tool_approval_artifact
               | Keeper_approval_rules_artifact
               | Keeper_identity_and_secrets_artifact
               | Agent_artifact_bundle _ -> ());
              Log.Keeper.debug
                "dashboard Keeper purge artifact: keeper=%s path=%s outcome=%s"
                keeper_name
                path
                (match outcome with
                 | Path_absent -> "absent"
                 | Path_removed -> "removed");
              remove rest))
    in
    let keepers_dir =
      Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
    in
    (* Before the plan, whose last entry takes the record of who wrote these
       turns. *)
    match Keeper_canonical_turn_store.delete_store ~keepers_dir ~keeper_id:keeper_name with
    | Error err -> Error (Keeper_canonical_turn_store.store_error_to_string err)
    | Ok () ->
      (match remove artifacts with
       | Error _ as error -> error
       | Ok () -> cleanup_keeper_config_sidecars ~keepers_dir ~keeper)
  in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
  in
  (* The Keeper's Memory writer holds its commit log and the writer lock, and
     writes the snapshot. It follows the Keeper registry, so it ends only for
     a Keeper that is out of it (RFC librarian-call-only-proposes §9.5). *)
  let memory_writer_ended () =
    match Keeper_memory_writers.find ~base_path:config.Workspace.base_path with
    | None -> Ok ()
    | Some writers ->
      (match Librarian_writers.retire writers keeper_name with
       | Librarian_writer.Retired_now -> Ok ()
       | Librarian_writer.Still_registered ->
         Error
           "the Keeper is in the Keeper registry, so its Memory writer goes on and its files \
            are not removed")
  in
  match memory_writer_ended () with
  | Error _ as registered -> registered
  | Ok () ->
  (* The files go one by one, so a purge that stopped part way, by an error or
     an exception, has still changed the Keeper's memory health row
     and removed files of its dated JSONL stores and its decision
     record, whose newest rows are kept in memory ([Dated_jsonl.read_fact],
     [Keeper_row_facts.newest_decision]). None of the signals raises. *)
  match
    Fun.protect
      ~finally:(fun () ->
        Dated_jsonl.directories_removed ();
        Keeper_row_facts.decision_records_removed ();
        Keeper_memory_health_input.written Inventory ~keepers_dir ~keeper_id:keeper_name)
      (fun () ->
        Eio_context.run_on_owner_domain (fun () ->
          Keeper_memory_lane.with_librarian_purge
            ~base_path:config.Workspace.base_path ~keeper_name remove_artifacts))
  with
  | Ok result -> result
  | Error error -> Error ("Librarian lane could not be stopped before purge: "
      ^ Keeper_memory_lane.purge_cancel_error_to_string error)
;;

let handle_dashboard_keeper_purge_completion config operation =
  match Event_bus_slots.get_masc () with
  | None -> Error "MASC lifecycle event bus is not installed"
  | Some _ ->
    (match operation.Keeper_shutdown_types.cleanup_intent.reason with
     | Keeper_shutdown_types.Dashboard_keeper_purge context ->
       let operation_id =
         Keeper_shutdown_types.Operation_id.to_string operation.operation_id
       in
       (match
          Server_schedule_consumers.cancel_keeper_schedules
            config
            ~keeper_name:operation.keeper_name
        with
        | Error error ->
          Error (Schedule_store.store_error_to_string error)
        | Ok () ->
          (match purge_keeper_artifacts config ~keeper_name:operation.keeper_name ~remove_configuration:true context with
           | Error _ as error -> error
           | Ok () ->
          Keeper_supervisor_publish_lifecycle.publish_lifecycle
            ~event:
              (Keeper_lifecycle_events.Custom_event
                 { verb = Keeper_lifecycle_events.Purged; phase = None })
            operation.keeper_name
            (Printf.sprintf
               "requested_name=%s shutdown_operation=%s"
               context.requested_name
               operation_id)
            ();
          Log.Keeper.info
            "dashboard Keeper purge completion delivered: keeper=%s operation=%s"
            operation.keeper_name
            operation_id;
          Ok ()))
     | Operator_stop_retain_meta
     | Operator_stop_remove_meta
     | Supervisor_cleanup ->
       Error "dashboard purge completion does not belong to a dashboard purge operation")
;;

let handle_keeper_lifecycle_completion config operation = function
  | Keeper_shutdown_types.Dashboard_keeper_purged ->
    handle_dashboard_keeper_purge_completion config operation
  | Supervisor_cleaned as action ->
    Keeper_supervisor_cleanup.handle_completion operation action
;;

module For_testing = struct
  let purge_keeper_artifacts = purge_keeper_artifacts
end

let keeper_purge_resolve_status = function
  | Keeper_dashboard_purge.Empty_requested_name -> `Bad_request
  | Invalid_requested_name _ -> `Bad_request
  | Keeper_metadata_unreadable _ -> `Internal_server_error
  | Keeper_metadata_name_mismatch _ -> `Conflict
  | Keeper_owner_unavailable _ -> `Service_unavailable
  | Keeper_operation_unreadable _ -> `Internal_server_error
  (* Not 500: the record is readable and the state is exact. It is a conflict
     the operator resolves by releasing the fence. *)
  | Keeper_purge_blocked _ -> `Conflict
;;

let keeper_purge_submit_status = function
  | Keeper_shutdown_runtime.Worker_start_error _ -> `Service_unavailable
  | Existing_operation_load_error _ -> `Internal_server_error
  | Prepare_error _
  | Existing_operation_lane_mismatch _
  | Existing_operation_intent_mismatch _ -> `Conflict
;;

(* The Keeper a new purge would delete. [Operator_admin] on a person's Keeper
   is nobody's and the route's permission knows no Keeper, so its owner is
   asked here, by the name the purge resolved. *)
let purge_target config requested_name =
  match Keeper_dashboard_purge.resolve config requested_name with
  | Error error ->
    Error
      ( (keeper_purge_resolve_status error :> Httpun.Status.t)
      , Keeper_dashboard_purge.resolve_error_to_string error )
  | Ok None -> Ok None
  | Ok
      (Some
         ( Keeper_dashboard_purge.Configuration_only { keeper_name }
         | Keeper_dashboard_purge.Runtime_keeper { keeper_name; meta = _ } )
       as target) ->
    (match Keeper_access.operator_edits_definition ~keeper:keeper_name with
     | Ok () -> Ok target
     | Error refusal ->
       let status : Httpun.Status.t =
         match refusal with
         | Keeper_access.Persons_keeper -> `Forbidden
         | Keeper_access.Authorization_unread -> `Service_unavailable
       in
       Error (status, Keeper_access.definition_refusal_to_string ~keeper:keeper_name refusal))
;;

let respond_keeper_purge_operation_accepted ~request reqd operation =
  match operation.Keeper_shutdown_types.cleanup_intent.reason with
  | Keeper_shutdown_types.Dashboard_keeper_purge _ ->
    Http.Response.json_value
      ~status:`Accepted
      ~compress:true
      ~request
      (`Assoc
         [ ("ok", `Bool true)
         ; ("accepted", `Bool true)
         ; ("target_kind", `String "keeper")
         ; ("keeper_name", `String operation.keeper_name)
         ; ( "operation_id"
           , `String
               (Keeper_shutdown_types.Operation_id.to_string
                  operation.operation_id) )
         ])
      reqd
  | Operator_stop_retain_meta
  | Operator_stop_remove_meta
  | Supervisor_cleanup ->
    respond_error
      ~status:`Internal_server_error
      ~request
      reqd
      "dashboard purge acceptance received a non-dashboard lifecycle operation"
;;

let cleanup_configuration_artifacts config keeper_name =
  match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
  | Error error -> Error (Schedule_store.store_error_to_string error)
  | Ok () -> purge_keeper_artifacts config ~keeper_name ~remove_configuration:false
      { Keeper_shutdown_types.requested_name = keeper_name }
;;

let respond_configuration_removal ~request reqd
    (receipt : Keeper_configuration_removal.receipt) =
  Http.Response.json_value ~request
    (`Assoc ["ok", `Bool true; "accepted", `Bool true;
      "target_kind", `String "keeper"; "operation_kind", `String "configuration_removal";
      "keeper_name", `String receipt.keeper_name;
      "operation_id", `String (Keeper_shutdown_types.Operation_id.to_string receipt.operation_id)]) reqd
;;

let keeper_purge_status_to_json (operation : Keeper_shutdown_types.t) =
  let completed = match operation.phase with
    | Finalized { completion = Completion_delivered Dashboard_keeper_purged; _ } -> true
    | Keeper_shutdown_types.Finalized { completion = Keeper_shutdown_types.Completion_delivered (Keeper_shutdown_types.Supervisor_cleaned);_}
    | Keeper_shutdown_types.Finalized { completion = (Keeper_shutdown_types.Completion_not_requested | (Keeper_shutdown_types.Completion_pending _ | Keeper_shutdown_types.Completion_delivery_failed _));_}
    | Keeper_shutdown_types.Prepared | Keeper_shutdown_types.Joining_lanes
    | Keeper_shutdown_types.Joined_idle | Keeper_shutdown_types.Finalizing_tasks _
    | Keeper_shutdown_types.Cleanup_ready _ | Keeper_shutdown_types.Reconciliation_required _
    | Keeper_shutdown_types.Owner_absent _ | Keeper_shutdown_types.Operator_absence_acknowledged _
    | Keeper_shutdown_types.Blocked _ | Keeper_shutdown_types.Superseded _ -> false in
  `Assoc ["completed", `Bool completed;
    "can_retry", `Bool (match operation.phase with
      | Finalized { completion = (Completion_pending Dashboard_keeper_purged
          | Completion_delivery_failed { action = Dashboard_keeper_purged; _ }); _ } -> true
      | Keeper_shutdown_types.Finalized { completion = Keeper_shutdown_types.Completion_pending (Keeper_shutdown_types.Supervisor_cleaned);_}
      | Keeper_shutdown_types.Finalized { completion = Keeper_shutdown_types.Completion_delivery_failed { action = Keeper_shutdown_types.Supervisor_cleaned;_};_}
      | Keeper_shutdown_types.Finalized { completion = (Keeper_shutdown_types.Completion_not_requested | Keeper_shutdown_types.Completion_delivered _);_}
      | Keeper_shutdown_types.Prepared | Keeper_shutdown_types.Joining_lanes
      | Keeper_shutdown_types.Joined_idle | Keeper_shutdown_types.Finalizing_tasks _
      | Keeper_shutdown_types.Cleanup_ready _ | Keeper_shutdown_types.Reconciliation_required _
      | Keeper_shutdown_types.Owner_absent _ | Keeper_shutdown_types.Operator_absence_acknowledged _
      | Keeper_shutdown_types.Blocked _ | Keeper_shutdown_types.Superseded _ -> false);
    "phase", `String (Keeper_shutdown_types.phase_to_string operation.phase);
    "failure", (match operation.phase with
      | Blocked failure -> `String failure.detail
      | Finalized { completion = Completion_delivery_failed { detail; _ }; _ } -> `String detail
      | Keeper_shutdown_types.Finalized { completion = (Keeper_shutdown_types.Completion_not_requested | (Keeper_shutdown_types.Completion_pending _ | Keeper_shutdown_types.Completion_delivered _));_}
      | Keeper_shutdown_types.Prepared | Keeper_shutdown_types.Joining_lanes
      | Keeper_shutdown_types.Joined_idle | Keeper_shutdown_types.Finalizing_tasks _
      | Keeper_shutdown_types.Cleanup_ready _ | Keeper_shutdown_types.Reconciliation_required _
      | Keeper_shutdown_types.Owner_absent _ | Keeper_shutdown_types.Operator_absence_acknowledged _
      | Keeper_shutdown_types.Superseded _ -> `Null);
    "operation", Keeper_shutdown_store.to_json operation]
;;

let validate_expected_workspace state json =
  let config = Mcp_server.workspace_config state in
  Result.map (fun json -> config, json)
    (Workspace.validate_expected_workspace ~config json)
;;

let respond_expected_workspace_error ~request reqd = function
  | Workspace.Invalid_workspace_precondition ->
    respond_error ~request reqd "invalid expected_workspace precondition"
  | Workspace.Workspace_precondition_failed ->
    let refusal = Request_workspace_precondition.Workspace_mismatch in
    Http.Response.json_value ~status:`Conflict ~request
      (Server_refusal.json
         ~code:Server_refusal.Code.(Workspace Workspace_precondition_failed)
         ~fields:[ "ok", `Bool false ]
         (Request_workspace_precondition.refusal_message refusal))
      reqd
;;

let add_delete_action_routes router =
  router
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/keepers/configuration-deletions/retry" (fun state _actor req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             try
               let json = Yojson.Safe.from_string body in
               match validate_expected_workspace state json with
               | Error error -> respond_expected_workspace_error ~request:req reqd error
               | Ok (config, json) ->
                 match Safe_ops.json_string_opt "keeper_name" json, Safe_ops.json_string_opt "operation_id" json with
                 | Some keeper_name, Some raw_id ->
                   (match Keeper_shutdown_types.Operation_id.of_string raw_id with
                    | Error detail -> respond_error ~request:req reqd detail
                    | Ok operation_id ->
                      match Keeper_configuration_removal.retry ~config ~keeper_name ~operation_id
                        ~cleanup:(cleanup_configuration_artifacts config) with
                      | Ok receipt -> respond_configuration_removal ~request:req reqd receipt
                      | Error error -> respond_error ~status:`Conflict ~request:req reqd
                          (Keeper_configuration_removal.error_to_string error))
                 | _ -> respond_error ~request:req reqd "keeper_name and operation_id are required"
             with Yojson.Json_error _ -> respond_error ~request:req reqd "invalid deletion retry JSON"))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/keepers/deletions/retry" (fun state _agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             try
               let json = Yojson.Safe.from_string body in
               match validate_expected_workspace state json with
               | Error error -> respond_expected_workspace_error ~request:req reqd error
               | Ok (config, json) ->
                 match Safe_ops.json_string_opt "keeper_name" json,
                       Safe_ops.json_string_opt "operation_id" json with
                 | Some keeper_name, Some raw_id ->
                   (match Keeper_shutdown_types.Operation_id.of_string raw_id with
                    | Error detail -> respond_error ~request:req reqd detail
                    | Ok operation_id ->
                      match Keeper_shutdown_runtime.retry_completion
                        ~config ~keeper_name ~operation_id with
                      | Ok operation -> respond_keeper_purge_operation_accepted ~request:req reqd operation
                      | Error `Not_ready -> respond_error ~status:`Conflict ~request:req reqd
                          "operation is not awaiting Dashboard purge completion"
                      | Error (`Submit error) -> respond_error
                          ~status:(keeper_purge_submit_status error) ~request:req reqd
                          (Keeper_shutdown_runtime.submit_error_to_string error))
                 | _ -> respond_error ~request:req reqd "keeper_name and operation_id are required"
             with Yojson.Json_error _ -> respond_error ~request:req reqd "invalid deletion retry JSON"))
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/keepers/deletions" (fun state _agent_name req reqd ->
           let config = Mcp_server.workspace_config state in
           match Keeper_shutdown_store.scan_inventory ~config with
           | Error error -> respond_error ~status:`Internal_server_error ~request:req reqd
               (Keeper_shutdown_store.error_to_string error)
           | Ok entries ->
             let operations, errors = List.fold_left (fun (operations, errors) entry ->
               match entry with
               | Keeper_shutdown_store.Operation operation ->
                 (match operation.cleanup_intent.reason with
                  | Dashboard_keeper_purge _ -> keeper_purge_status_to_json operation :: operations, errors
                  | Keeper_shutdown_types.Operator_stop_retain_meta
                  | Keeper_shutdown_types.Operator_stop_remove_meta
                  | Keeper_shutdown_types.Supervisor_cleanup -> operations, errors)
               | Corrupt_record record ->
                 operations, `Assoc ["keeper_name", `String record.keeper_name;
                   "operation_id", `String (Keeper_shutdown_types.Operation_id.to_string record.operation_id);
                   "error", `String (Keeper_shutdown_store.error_to_string record.error)] :: errors)
               ([], []) entries in
             let configuration_removals, configuration_errors =
               match Keeper_configuration_removal.list ~config with
               | Ok inventory -> List.map Keeper_configuration_removal.to_json inventory.receipts, inventory.errors
               | Error error -> [], [Keeper_configuration_removal.error_to_string error] in
             Http.Response.json_value ~request:req
               (`Assoc ["operations", `List (List.rev operations);
                 "errors", `List (List.rev errors);
                 "configuration_removals", `List configuration_removals;
                 "configuration_errors", `List (List.map (fun error -> `String error) configuration_errors)]) reqd)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/board/delete" (fun _state _agent_name req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let json = Yojson.Safe.from_string body_str in
             match Safe_ops.json_string_opt "post_id" json with
             | None ->
                 respond_error ~request:req reqd (invalid_request "post_id")
             | Some post_id ->
             match Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id with
             | Ok outcome ->
                 let status, persistence, applied, details =
                   match outcome with
                   | Board.Durable_deletion -> `OK, "durable", true, []
                   | Board.Deletion_persistence_pending detail ->
                     `Accepted, "pending", true, ["detail", `String detail]
                   | Board.Deletion_decision_pending detail ->
                     `Accepted, "decision_pending", false, ["detail", `String detail]
                 in
                 Http.Response.json_value ~status ~request:req
                   (`Assoc
                     ([ "ok", `Bool true
                      ; "post_id", `String post_id
                      ; "applied", `Bool applied
                      ; "persistence", `String persistence
                      ] @ details)) reqd
             | Error err ->
                 let status =
                   match err with
                   | Board.Invalid_id _ | Board.Validation_error _ -> `Bad_request
                   | Board.Post_not_found _ | Board.Comment_not_found _ -> `Not_found
                   | Board.Io_error _ | Board.Recipient_lookup_failed _ -> `Service_unavailable
                   | Board.Already_voted _ | Board.Already_exists _ -> `Conflict
                   | Board.Unauthorized _ -> `Forbidden
                 in
                 respond_error ~status ~request:req reqd
                   (Board_tool.board_error_to_string err)
           with Yojson.Json_error _ ->
             respond_error ~request:req reqd (invalid_request "post_id")
         )
       )

  (* Pin is an operator-curated board mutation: same CanAdmin gate and auth
     helper as board/delete, so it lives alongside it rather than as an
     agent-facing MCP tool (which would let any keeper self-pin). *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/board/pin" (fun _state _agent_name req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let json = Yojson.Safe.from_string body_str in
             match Safe_ops.json_string_opt "post_id" json with
             | None ->
                 respond_error ~request:req reqd (invalid_request "post_id")
             | Some post_id ->
             (* Only omission selects the route's default. An explicit null,
                a duplicate key or a string is not a pin request. *)
             let values = match json with
               | `Assoc fields -> List.filter_map
                   (fun (key, value) -> if key = "pinned" then Some value else None) fields
               | _ -> []
             in
             match (match values with
               | [] -> Ok true
               | [`Bool value] -> Ok value
               | _ -> Error ()) with
             | Error () -> respond_error ~request:req reqd "pinned must be a boolean"
             | Ok pinned ->
             match Board_dispatch.set_pinned ~post_id ~pinned with
             | Ok () ->
                 Http.Response.json_value ~compress:true ~request:req
                   (`Assoc [ "ok", `Bool true; "post_id", `String post_id; "pinned", `Bool pinned ]) reqd
             | Error err ->
                 respond_error ~status:`Not_found ~request:req reqd
                   (Board_tool.board_error_to_string err)
           with Yojson.Json_error _ ->
             respond_error ~request:req reqd (invalid_request "post_id")
         )
       )

  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/tasks/delete" (fun state _agent_name req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let original = Yojson.Safe.from_string body_str in
             match validate_expected_workspace state original with
             | Error error -> respond_expected_workspace_error ~request:req reqd error
             | Ok (config, json) ->
               let target = match json with
                 | `Assoc ["task_id", `String id] -> Some id
                 | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None in
               match target with
               | None -> respond_error ~request:req reqd (invalid_request "task_id")
               | Some raw_task_id ->
                 match Masc_domain.task_deletion_task_id_of_string raw_task_id with
                 | Error msg ->
                     respond_error ~status:`Bad_request ~request:req reqd
                       (Printf.sprintf "invalid task_id: %s" msg)
                 | Ok validated_task_id ->
                   let task_id = Masc_domain.task_deletion_task_id_to_string validated_task_id in
                   (* The same captured config passed the root check and performs the deletion.
                      Older callers omit the precondition and get no workspace acknowledgement. *)
                   let checked = match Yojson.Safe.Util.member "expected_workspace" original with
                     | `Assoc _ as roots -> ["workspace", roots]
                     | `List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> [] in
                   match Workspace.delete_task_r config ~task_id with
                   | Ok outcome ->
                       let status, errors = match outcome with
                         | Workspace.Task_deleted -> "deleted", []
                         | Workspace.Task_already_absent -> "already_absent", []
                         | Workspace.Task_delete_cleanup_failed errors -> "cleanup_failed", errors in
                       Http.Response.json_value ~request:req
                         (`Assoc (["ok", `Bool (errors = []); "task_id", `String task_id;
                           "task_deleted", `Bool true; "status", `String status;
                           "errors", `List (List.map (fun error -> `String error) errors)] @ checked)) reqd
                   | Error err ->
                       respond_error ~status:`Internal_server_error ~request:req reqd
                         (Printf.sprintf "task delete failed: %s" (Masc_domain.masc_error_to_string err))
           with Yojson.Json_error _ ->
             respond_error ~request:req reqd (invalid_request "task_id")
         )
       )

  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/agents/purge" (fun state actor req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let json = Yojson.Safe.from_string body_str in
             (* Validate and dispatch against one captured workspace.  The
                check precedes both existing-operation retries and new purges. *)
             match validate_expected_workspace state json with
             | Error error -> respond_expected_workspace_error ~request:req reqd error
             | Ok (config, json) ->
             let target =
               match json with
               | `Assoc fields ->
                   List.filter_map
                     (fun (key, value) -> if key = "expected_target_kind" then Some value else None)
                     fields
               | _ -> []
             in
             (match Safe_ops.json_string_opt "agent_name" json, target with
             | None, _ ->
               respond_error ~request:req reqd (invalid_request "agent_name")
             | Some _, target when target <> [] && target <> [`String "keeper"] ->
               respond_error ~status:`Bad_request ~request:req reqd "invalid expected_target_kind"
             | Some requested_name, target ->
               (match
                  Keeper_dashboard_purge.existing_operation
                    config
                    requested_name
                with
                | Error error ->
                  respond_error
                    ~status:(keeper_purge_resolve_status error)
                    ~request:req
                    reqd
                    (Keeper_dashboard_purge.resolve_error_to_string error)
                | Ok (Some operation) ->
                  respond_keeper_purge_operation_accepted
                    ~request:req
                    reqd
                    operation
                | Ok None ->
                  (match purge_target config requested_name with
                  | Error (status, detail) -> respond_error ~status ~request:req reqd detail
                  | Ok (Some (Keeper_dashboard_purge.Configuration_only { keeper_name })) ->
                    (match Keeper_configuration_removal.submit ~config ~keeper_name ~actor
                      ~cleanup:(cleanup_configuration_artifacts config) with
                     | Ok receipt -> respond_configuration_removal ~request:req reqd receipt
                     | Error error -> respond_error ~status:`Conflict ~request:req reqd
                         (Keeper_configuration_removal.error_to_string error))
                  | Ok (Some (Keeper_dashboard_purge.Runtime_keeper keeper_target)) ->
                  (match
                     Keeper_dashboard_purge.submit
                       ~config
                       ~actor
                       keeper_target
                   with
                   | Error error ->
                     respond_error
                       ~status:(keeper_purge_submit_status error)
                       ~request:req
                       reqd
                       (Keeper_shutdown_runtime.submit_error_to_string error)
                   | Ok operation ->
                     respond_keeper_purge_operation_accepted
                       ~request:req
                       reqd
                       operation)
                  | Ok None when target <> [] ->
                    respond_error ~status:`Not_found ~request:req reqd "keeper not found"
                  | Ok None ->
                    (match resolve_plain_agent_target config requested_name with
                    | Error error ->
                      respond_error
                        ~status:(plain_agent_resolve_status error)
                        ~request:req
                        reqd
                        (plain_agent_resolve_error_to_string error)
                    | Ok (Some agent_name) ->
                      (match
                         purge_agent_filesystem_artifacts
                           ~validate_alias:validate_agent_alias
                           config
                           [ agent_name ]
                       with
                       | Error msg ->
                         respond_error
                           ~status:`Internal_server_error
                           ~request:req
                           reqd
                           msg
                       | Ok cleanup_results ->
                      Http.Response.json_value ~compress:true ~request:req
                        (`Assoc
                           [
                             ("ok", `Bool true);
                             ("accepted", `Bool false);
                             ("target_kind", `String "agent");
                             ("agent_name", `String agent_name);
                             ( "cleanup_results",
                               `List
                                 (List.map agent_purge_cleanup_result_to_json
                                    cleanup_results) );
                           ])
                        reqd)
                    | Ok None ->
                      respond_error ~status:`Not_found ~request:req reqd
                        "agent or keeper not found"))))
           with Yojson.Json_error _ ->
             respond_error ~request:req reqd (invalid_request "agent_name")
         )
       )
