(* Server_runtime_startup_maintenance — startup pruning.
   Extracted from server_runtime_bootstrap.ml during godfile decomposition.
   Contains JSONL pruning and startup maintenance tasks. *)

(* ── Startup pruning ───────────────────────────────── *)

module Retention_directory = Fs_compat.Retention_directory

(* A flat-store file matches [<name><ext>] or a numeric rotation sibling
   [<name><ext>.<n>] (runtime-manifests rotate whole files to [.jsonl.1], and
   process logs rotate to [.log.1]). Any other extension is never removed. *)
let has_numeric_rotation_suffix ~ext name =
  Filename.check_suffix name ext
  ||
  match String.rindex_opt name '.' with
  | None -> false
  | Some dot ->
    let rot = String.sub name (dot + 1) (String.length name - dot - 1) in
    rot <> ""
    && String.for_all (fun c -> c >= '0' && c <= '9') rot
    && Filename.check_suffix (String.sub name 0 dot) ext

let is_flat_jsonl_file name = has_numeric_rotation_suffix ~ext:".jsonl" name

let is_flat_log_or_jsonl_file name =
  is_flat_jsonl_file name || has_numeric_rotation_suffix ~ext:".log" name

(* Decisions use the observed mtime, and deletion remains relative to its
   held parent even if any pathname above it is replaced. Matching leaves are
   inspected and unlinked in bounded batches through [Fs_compat] so large flat
   directories do not pay one cross-domain systhread hop per file. *)
let prune_flat_files_in ~matches ~days directory =
  if days <= 0 then 0
  else
    (* NDT-OK: file retention is explicitly measured against wall-clock mtime. *)
    let cutoff = Unix.gettimeofday () -. (float_of_int days *. Masc_time_constants.day) in
    Retention_directory.names directory
    |> List.filter matches
    |> Retention_directory.remove_regular_files ~older_than:cutoff directory

let logs_prune_max_depth = 4

let is_owned_dir_nofollow ~expected_uid path =
  match Unix.lstat path with
  | stat -> stat.Unix.st_kind = Unix.S_DIR && stat.Unix.st_uid = expected_uid
  | exception Unix.Unix_error _ -> false

(* Prune [.jsonl], [.jsonl.<n>], [.log], and [.log.<n>] regular files under
   [logs/] up to [max_depth] nested directory levels via held descriptors,
   then remove owner-owned child directories that are empty after pruning.
   Never removes [logs/] itself, never follows symlinks, and ignores
   [ENOTEMPTY]/[EEXIST]/[ENOENT]/[ENOTDIR]/[ELOOP] races. Returns the number
   of regular files removed. *)
let prune_logs_tree ~cutoff ~expected_uid ~max_depth ~dir_path directory =
  let rec walk ~depth ~dir_path directory =
    let before_names = Retention_directory.names directory in
    let matching = List.filter is_flat_log_or_jsonl_file before_names in
    let files_removed =
      Retention_directory.remove_regular_files ~older_than:cutoff directory matching
    in
    if depth >= max_depth
    then files_removed, files_removed = List.length before_names
    else
      let total_removed, removed_children =
        Retention_directory.fold_children directory ~init:(files_removed, 0)
          ~f:(fun (count, empty_dirs) name child ->
            let child_path = Filename.concat dir_path name in
            if not (is_owned_dir_nofollow ~expected_uid child_path)
            then count, empty_dirs
            else
              let nested, child_empty =
                walk ~depth:(depth + 1) ~dir_path:child_path child
              in
              let dir_removed =
                if child_empty && is_owned_dir_nofollow ~expected_uid child_path
                then
                  (match Retention_directory.remove_empty_child_checked directory name with
                   | true -> 1
                   | false -> 0
                   | exception
                       Unix.Unix_error
                         ( ( Unix.ENOTEMPTY
                           | Unix.EEXIST
                           | Unix.ENOENT
                           | Unix.ENOTDIR
                           | Unix.ELOOP )
                         , _
                         , _ ) -> 0)
                else 0
              in
              count + nested, empty_dirs + dir_removed)
      in
      total_removed, files_removed + removed_children = List.length before_names
  in
  fst (walk ~depth:0 ~dir_path directory)

let prune_flat_jsonl_in ~days = prune_flat_files_in ~matches:is_flat_jsonl_file ~days

let prune_flat_jsonl_older_than ~days dir =
  if days <= 0 then 0
  else match Retention_directory.with_root dir (prune_flat_jsonl_in ~days) with
    | None -> 0
    | Some count -> count

let keeper_scoped_flat_stores = [ "raw-traces"; "runtime-manifests" ]

(* A Keeper's memory health row reads the newest turn record that carries a
   response observation, so removing its old day files can change the row.
   The patchbay rack ([Query.patchbay]) counts each cable's passage lines and
   shows the time of the oldest one, and the pass removes the oldest days, so
   removing passage day files changes the rack. No other dated store is read
   by the row or the rack. *)
let pruned_store ~masc_root location =
  let module Store = Dated_jsonl.Store in
  match Store.keeper_store location with
  | Some (keeper, Store.Keeper.Turn_records) ->
    Keeper_memory_health_input.written
      ~keepers_dir:(Filename.concat masc_root Common.keepers_runtime_dirname)
      ~keeper_id:keeper
  | Some
      ( _
      , Store.Keeper.(
          ( Metrics | Execution_receipts | Provider_inputs | Provider_input_message_rows | Prompt_captures
          | Memory_recall_artifacts | Crash_events )) ) -> ()
  | None -> (
    match Store.of_location location with
    | Store.Root Store.Root.Patchbay_passages ->
      Workspace_dataset_event.announce Workspace_dataset_event.Patchbay
    | Store.Root
        Store.Root.(
          ( Transition_audit | Audit_approvals | Tool_events | Verdicts | Audit | Telemetry | Events
          | Activity_events | Tool_calls | Tool_usage | Agent_core_events | Costs | Provider_usage_history
          | Wire_capture | Schedule_signals | Telemetry_coverage_gaps ))
    | Store.Reaction_ledger | Store.Decision_audit -> ()
    (* [Store.keeper_store] names every location [Store.keeper] made, so a
       per-keeper store never reaches this match. *)
    | Store.Keeper (_ : Store.Keeper.t) -> ())
;;

(* Both startup and the periodic pass share one admitted physical root and
   the existing closed dated-store declarations/retention windows. *)
let prune_shared_jsonl_stores ~days ~masc_root =
  let root = Dated_jsonl.Store.root_of_masc_dir masc_root in
  match Dated_jsonl.Store.with_retention_root root (fun held ->
    let prune_children components =
      Retention_directory.descend held components (fun parent ->
        Retention_directory.fold_children parent ~init:0
          ~f:(fun count _name child -> count + prune_flat_jsonl_in ~days child)) in
    let prune_keepers_flat () =
      if days <= 0 then 0
      else
        Retention_directory.descend held [ Common.keepers_runtime_dirname ] (fun keepers ->
          Retention_directory.fold_children keepers ~init:0
            ~f:(fun count _name keeper ->
              let child_names = Retention_directory.names keeper in
              List.fold_left (fun count store ->
                if List.mem store child_names
                then count + Retention_directory.descend keeper [ store ] (prune_flat_jsonl_in ~days)
                else count)
                count keeper_scoped_flat_stores))
    in
    let dated_removed =
      Dated_jsonl.prune_listed_stores_bound root held ~operator_window_days:days
        ~on_pruned:(pruned_store ~masc_root)
    in
    let flat_other_removed =
      if days <= 0 then 0
      else
        (* NDT-OK: file retention is explicitly measured against wall-clock mtime. *)
        let cutoff =
          Unix.gettimeofday () -. (float_of_int days *. Masc_time_constants.day)
        in
        let expected_uid = Unix.geteuid () in
        let logs_dir =
          Filename.concat
            (Filename.concat
               (Fs_compat.realpath (Filename.dirname masc_root))
               (Filename.basename masc_root))
            Common.logs_dirname
        in
        Retention_directory.descend held [ Common.logs_dirname ]
          (prune_logs_tree ~cutoff ~expected_uid ~max_depth:logs_prune_max_depth
             ~dir_path:logs_dir)
        + prune_children [ "trajectories" ]
        + prune_children [ Keeper_chat_event_log.events_dirname ]
        + prune_children [ Keeper_chat_event_log.turn_events_dirname ]
        + Retention_directory.descend held [ "messages" ]
            (prune_flat_files_in ~matches:(fun name -> Filename.check_suffix name ".json") ~days)
    in
    let flat_keepers_removed = prune_keepers_flat () in
    dated_removed + flat_other_removed + flat_keepers_removed) with
  | None -> 0
  | Some count -> count

type jsonl_prune_outcome = {
  pruned : int;
  days : int;
}

(* One prune at the configured window. The startup pass and the 24h
   periodic pass both call this, so both read the window from the one
   [maintenance.jsonl_retention_days] reader. *)
let prune_jsonl_at_resolved_window ~base_path =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let days = Env_config_runtime_services.Maintenance.jsonl_retention_days () in
  let invalidate = ref true in
  let pruned = Fun.protect ~finally:(fun () ->
    if !invalidate then Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Telemetry)
    (fun () ->
      let removed = prune_shared_jsonl_stores ~days ~masc_root in
      invalidate := removed > 0;
      removed) in
  { pruned; days }

let startup_prune_jsonl (state : Mcp_server.server_state) =
  let config = Mcp_server.workspace_config state in
  let outcome = prune_jsonl_at_resolved_window ~base_path:config.base_path in
  if outcome.pruned > 0 then
    Log.Misc.info "startup prune: pruned %d old JSONL day-files (retention=%dd)"
      outcome.pruned outcome.days


(** Inventory maintenance excludes guest start/adoption through deletion.
    Apple preserves names derived from current readable declarations regardless
    of the previous server PID; unresolved inventories/declarations preserve.
    Other backend ownership rules remain runtime-specific. *)
let startup_sweep_microvm_guests (state : Mcp_server.server_state) =
  let timeout_sec = Env_config_sandbox.Runtime.microvm_remove_timeout_sec () in
  let config = Mcp_server.workspace_config state in
  let outcomes =
    Keeper_turn_sandbox_runtime.sweep_abandoned_microvm_guests
      ~base_path:config.base_path
      ~command_available:Executable_path.command_available
      ~timeout_sec
      ~is_pid_alive:Keeper_sandbox_runtime.pid_alive
      ~run_argv:(fun ~timeout_sec argv ->
        Process_eio.run_argv_with_status ~timeout_sec argv)
  in
  (match outcomes with
   | [] ->
     Log.Misc.info
       "startup microvm sweep swept no runtime: none of %s has both its CLI on \
        PATH and a guest listing this build can scope to a base path"
       (String.concat ", " Keeper_microvm_backend.valid_strings)
   | outcomes ->
     List.iter
       (fun (backend, (outcome : Keeper_sandbox_microvm.sweep_outcome)) ->
          (match outcome.removed with
           | [] -> ()
           | removed ->
             Log.Misc.info
               "startup sweep: removed %d abandoned %s guest(s): %s"
               (List.length removed)
               (Keeper_microvm_backend.to_string backend)
               (String.concat ", " removed));
          List.iter
            (fun (container_id, detail) ->
               Log.Misc.warn
                 "startup sweep: %s maintenance target %s could not settle: %s"
                 (Keeper_microvm_backend.to_string backend)
                 container_id
                 detail)
            outcome.failed)
       outcomes);
  match
    Keeper_turn_sandbox_runtime.sweep_abandoned_apple_policy_networks
      ~base_path:config.base_path
      ~command_available:Executable_path.command_available
      ~timeout_sec
  with
  | None -> ()
  | Some outcome ->
    (match outcome.removed with
     | [] -> ()
     | removed ->
       Log.Misc.info
         "startup sweep: removed %d abandoned Apple policy network(s): %s"
         (List.length removed)
         (String.concat ", " removed));
    List.iter
      (fun (target, detail) ->
         Log.Misc.warn
           "startup sweep: Apple policy network %s could not settle: %s"
           target
           detail)
      outcome.failed
;;

(* The pass counts instances every minute; the
   bytes are read here once, because the observation tree holds hundreds of
   thousands of files. *)
let startup_count_superseded_lanes (state : Mcp_server.server_state) =
  let config = Mcp_server.workspace_config state in
  match Lane_addon_runtime.superseded_reading ~config with
  | Error detail -> Log.Server.warn "[Startup] superseded Lane census: %s" detail
  | Ok { root; eligible; kept } ->
    (match
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         Lane_addon_superseded_census.count ~root ~eligible ~kept)
     with
     | Error detail -> Log.Server.warn "[Startup] superseded Lane census: %s" detail
     | Ok report ->
       Log.Server.info
         "[Startup] superseded Lane census: eligible=%d eligible_bytes=%Ld kept=%d \
          kept_bytes=%Ld observations_bytes=%Ld"
         report.eligible report.eligible_bytes report.kept report.kept_bytes
         report.observations_bytes)
;;

(* [typesafeai].excluded_keepers names keepers by name, so a misspelt name
   excludes nobody and looks as if it did. The keepers of a base path are
   declared by <keepers_dir>/<name>.toml. The name a file holds inside is not
   asked: a file that names another Keeper is refused under both names, so it
   must not vouch for the second one. Each excluded name with no such
   declaration is reported, one line per name, when the server is up and the
   runtime table is loaded. The directory is a parameter so a test can point
   it at one of its own. *)
let declared_keeper_names ~keepers_dir =
  match Keeper_types_profile_toml.keeper_toml_files keepers_dir with
  | exception Sys_error detail -> Error detail
  | None -> Error (keepers_dir ^ ": missing or not a directory")
  | Some paths ->
    Ok
      (List.filter_map
         (fun path ->
            Keeper_types_profile_toml.keeper_name_of_toml_path path
            |> Result.to_option
            |> Option.map Keeper_id.Keeper_name.to_string)
         paths)
;;

let unknown_typesafeai_exclusions ~keepers_dir =
  Result.map
    (fun known -> Typesafeai_config.unknown_excluded_keepers ~known)
    (declared_keeper_names ~keepers_dir)
;;

let report_unknown_typesafeai_exclusions ~base_path =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match unknown_typesafeai_exclusions ~keepers_dir with
  | Error detail ->
    Log.Server.warn
      "[typesafeai].excluded_keepers could not be checked against declarations in %s: %s"
      keepers_dir
      detail
  | Ok names ->
    List.iter
      (fun name ->
         Log.Server.warn
           "[typesafeai].excluded_keepers names %S, but no keeper of this base path is declared \
            by that name (%s/%s.toml): it excludes nobody"
           name
           keepers_dir
           name)
      names
;;

let report_unarmed_typesafeai_destinations () =
  List.iter
    (fun (destination : Runtime_schema.typesafeai_destination) ->
       Log.Server.warn
         "[typesafeai].destinations names %s (%s), but its api_key_env %S holds no key: it is \
          left out of the walk"
         (Typesafeai_client.endpoint_for_observation destination.endpoint)
         destination.model
         destination.api_key_env)
    (Typesafeai_config.unarmed_destinations ())
;;

type task =
  | Jsonl_retention
  | Microvm_guest_sweep
  | Superseded_lane_census
  | Orphan_hygiene_sweep
  | Evicted_marker_prune

let task_name = function
  | Jsonl_retention -> "jsonl_prune"
  | Microvm_guest_sweep -> "microvm_guest_sweep"
  | Superseded_lane_census -> "superseded_lane_census"
  | Orphan_hygiene_sweep -> "orphan_hygiene_sweep"
  | Evicted_marker_prune -> "evicted_marker_prune"

let is_lowercase_sha256_hex s =
  String.length s = 64
  && String.for_all
       (function
         | '0' .. '9' | 'a' .. 'f' -> true
         | _ -> false)
       s
;;

let path_is_absent path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | _ -> false
  | exception Unix.Unix_error _ -> false
;;

let list_dir_entries_nofollow dir =
  match Unix.lstat dir with
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
    (try Ok (Array.to_list (Sys.readdir dir)) with
     | Sys_error detail -> Error detail
     | Unix.Unix_error (err, _, _) -> Error (Unix.error_message err))
  | _ -> Ok []
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
;;

(* Compute the newest mtime across a file or directory tree without following
   symlinks. Returns [None] if any symlink, wrong owner, or stat/read error is
   observed so callers fail closed and preserve the entry. *)
let rec tree_newest_mtime_nofollow ~expected_uid path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> None
  | stat when stat.Unix.st_uid <> expected_uid -> None
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_LNK -> None
     | Unix.S_DIR ->
       (match Sys.readdir path with
        | exception Sys_error _ -> None
        | exception Unix.Unix_error _ -> None
        | entries ->
          Array.fold_left
            (fun acc name ->
               match acc with
               | None -> None
               | Some current_max ->
                 (match
                    tree_newest_mtime_nofollow ~expected_uid (Filename.concat path name)
                  with
                  | None -> None
                  | Some child_max -> Some (Float.max current_max child_max)))
            (Some stat.Unix.st_mtime)
            entries)
     | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
       Some stat.Unix.st_mtime)
;;

(* Remove an owned file or directory tree bottom-up without following symlinks.
   Re-checks [lstat] ownership and file kind before every unlink/rmdir. *)
let rec remove_owned_tree_nofollow ~expected_uid path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
  | stat when stat.Unix.st_uid <> expected_uid -> Error "entry is not owned by effective uid"
  | { Unix.st_kind = Unix.S_LNK; _ } -> Error "refusing to remove symbolic link"
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (match Sys.readdir path with
     | exception Sys_error detail -> Error detail
     | exception Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
     | entries ->
       let children_result =
         Array.fold_left
           (fun acc name ->
              match acc with
              | Error _ as err -> err
              | Ok () -> remove_owned_tree_nofollow ~expected_uid (Filename.concat path name))
           (Ok ())
           entries
       in
       match children_result with
       | Error _ as err -> err
       | Ok () ->
         (match Unix.rmdir path with
          | () -> Ok ()
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
          | exception Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)))
  | { Unix.st_kind = Unix.S_REG; _ } ->
    (match Unix.unlink path with
     | () -> Ok ()
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
     | exception Unix.Unix_error (err, _, _) -> Error (Unix.error_message err))
  | { Unix.st_kind = (Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK); _ } ->
    Error "refusing to remove non-regular filesystem entry"
;;

let prune_settled_verifier_executions ?now ~base_path ~days () =
  if days <= 0
  then Ok 0
  else (
    let masc_root = Common.masc_dir_from_base_path ~base_path in
    let exec_root = Filename.concat masc_root "verifier-executions" in
    match Fs_compat.inspect_owned_directory_chain ~ownership_root:base_path exec_root with
    | Error rejection ->
      Error (Fs_compat.owned_directory_chain_rejection_to_string rejection)
    | Ok Fs_compat.Owned_directory_missing -> Ok 0
    | Ok (Fs_compat.Owned_directory _) ->
      let store =
        Lane_addon_store.create ~root:(Lane_addon_store.directory ~masc_dir:masc_root)
      in
      (match
         Lane_addon_tool_request_owner.load_scope ~store ~scope:Verifier_review_owner.scope
       with
       | Error err -> Error (Lane_addon_tool_request_owner.error_to_string err)
       | Ok records ->
         let live_digests =
           List.fold_left
             (fun acc (record : Lane_addon_tool_request_owner.retained) ->
                Set_util.StringSet.add record.request_digest acc)
             Set_util.StringSet.empty
             records
         in
         (* NDT-OK: settled verifier execution retention is wall-clock mtime based. *)
         let now = match now with Some ts -> ts | None -> Unix.gettimeofday () in
         let cutoff = now -. (float_of_int days *. Masc_time_constants.day) in
         let expected_uid = Unix.geteuid () in
         (match list_dir_entries_nofollow exec_root with
          | Error detail -> Error detail
          | Ok entries ->
            let removed =
              List.fold_left
                (fun count name ->
                   if is_lowercase_sha256_hex name
                      && not (Set_util.StringSet.mem name live_digests)
                   then (
                     let path = Filename.concat exec_root name in
                     match Unix.lstat path with
                     | stat when stat.Unix.st_kind = Unix.S_DIR && stat.Unix.st_uid = expected_uid ->
                       (match tree_newest_mtime_nofollow ~expected_uid path with
                        | Some newest when newest <= cutoff ->
                          (match remove_owned_tree_nofollow ~expected_uid path with
                           | Ok () -> count + 1
                           | Error _ -> count)
                        | Some _ | None -> count)
                     | _ -> count
                     | exception Unix.Unix_error _ -> count)
                   else count)
                0
                entries
            in
            Ok removed)))
;;

let merge_atomic_reports (a : Fs_compat.atomic_orphan_cleanup_report)
    (b : Fs_compat.atomic_orphan_cleanup_report) =
  { Fs_compat.inspected = a.inspected + b.inspected
  ; deleted = a.deleted + b.deleted
  ; preserved = a.preserved + b.preserved
  ; failures = a.failures @ b.failures
  }
;;

let path_within_root ~root path =
  let norm p =
    match Unix.realpath p with
    | resolved -> resolved
    | exception Unix.Unix_error _ -> p
  in
  let r = norm root in
  let p = norm path in
  String.equal p r || String.starts_with ~prefix:(r ^ Filename.dir_sep) p
;;

let sweep_atomic_orphans ~base_path =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let recovery_parent =
    Filename.concat masc_root Fs_compat.Publication_recovery.directory_leaf
  in
  let sweep_one ?recovery_parent ?recovery_ownership_root ~ownership_root dir acc =
    let report =
      Fs_compat.cleanup_atomic_orphans
        ~unlink_private_jsonl_stages:true
        ?recovery_parent
        ?recovery_ownership_root
        ~ownership_root
        ~base_path:dir
        ()
    in
    merge_atomic_reports acc report
  in
  let empty = { Fs_compat.inspected = 0; deleted = 0; preserved = 0; failures = [] } in
  let keepers_dir = Filename.concat masc_root Common.keepers_runtime_dirname in
  let keeper_subdirs =
    match list_dir_entries_nofollow keepers_dir with
    | Error _ -> []
    | Ok names ->
      List.filter_map
        (fun name ->
           let path = Filename.concat keepers_dir name in
           match Unix.lstat path with
           | stat when stat.Unix.st_kind = Unix.S_DIR -> Some path
           | _ -> None
           | exception Unix.Unix_error _ -> None)
        names
  in
  let in_workspace_dirs =
    [ masc_root
    ; keepers_dir
    ; Filename.concat masc_root Workspace_init.traces_dirname
    ; Filename.concat masc_root Keeper_gate_path.dirname
    ]
    @ keeper_subdirs
  in
  let report =
    List.fold_left
      (fun acc dir ->
         sweep_one ~recovery_parent ~ownership_root:base_path dir acc)
      empty
      in_workspace_dirs
  in
  let config_keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  if path_within_root ~root:base_path config_keepers
  then sweep_one ~recovery_parent ~ownership_root:base_path config_keepers report
  else
    (* config_keepers lands outside the workspace only through a symlink
       (.masc, .masc/config or keepers). Route its recovery into classified
       <masc_root>/fs-publication-recovery rather than creating an unclassified
       <config_keepers>/.recovered directory that would stall Tool_blob_sweep. *)
    sweep_one
      ~recovery_parent
      ~recovery_ownership_root:base_path
      ~ownership_root:config_keepers
      config_keepers
      report
;;

type stale_lock_sweep_report =
  { removed : int
  ; kept_held : int
  ; kept_target_present : int
  ; failed : int
  }

let record_lock_outcome report = function
  | File_lock_eio.Stale_lock_removed -> { report with removed = report.removed + 1 }
  | File_lock_eio.Stale_lock_kept_held -> { report with kept_held = report.kept_held + 1 }
  | File_lock_eio.Stale_lock_kept_target_present ->
    { report with kept_target_present = report.kept_target_present + 1 }
  | File_lock_eio.Stale_lock_already_absent -> report
  | File_lock_eio.Stale_lock_cleanup_failed _ -> { report with failed = report.failed + 1 }
;;

let record_private_jsonl_lock_outcome report = function
  | Fs_compat.Private_jsonl_stale_lock_removed -> { report with removed = report.removed + 1 }
  | Fs_compat.Private_jsonl_stale_lock_kept_held -> { report with kept_held = report.kept_held + 1 }
  | Fs_compat.Private_jsonl_stale_lock_kept_target_present ->
    { report with kept_target_present = report.kept_target_present + 1 }
  | Fs_compat.Private_jsonl_stale_lock_already_absent -> report
  | Fs_compat.Private_jsonl_stale_lock_cleanup_failed _ -> { report with failed = report.failed + 1 }
;;

let antigravity_owner_leaf_of_lock_name name =
  let prefix = "antigravity-" in
  let suffix = ".prepare.lock" in
  if Runtime_antigravity_home.is_keeper_prepare_lock_name name
     && String.starts_with ~prefix name
     && Filename.check_suffix name suffix
  then (
    let plen = String.length prefix in
    let slen = String.length suffix in
    let len = String.length name - plen - slen in
    if len > 0
    then (
      let leaf = String.sub name plen len in
      if not (String.contains leaf '/') then Some leaf else None)
    else None)
  else None
;;

let sweep_stale_durable_locks ~base_path =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let init = { removed = 0; kept_held = 0; kept_target_present = 0; failed = 0 } in
  (* 1. antigravity-<owner_leaf>.prepare.lock (File_lock_eio-owned) *)
  let report =
    match list_dir_entries_nofollow masc_root with
    | Error _ -> init
    | Ok entries ->
      List.fold_left
        (fun acc name ->
           match antigravity_owner_leaf_of_lock_name name with
           | None -> acc
           | Some owner_leaf ->
             let lock_path = Filename.concat masc_root name in
             let target_dir =
               Runtime_antigravity_home.keeper_home_dir ~runtime_root:masc_root ~owner_leaf
             in
             record_lock_outcome
               acc
               (File_lock_eio.unlink_if_unheld
                  ~lock_path
                  ~target_absent:(fun () -> path_is_absent target_dir)))
        init
        entries
  in
  (* 2. board_attention_candidates/<sanitized_keeper>.jsonl.lock and
        board_attention_partitions/<sanitized_keeper>.jsonl.lock
        (Fs_compat private JSONL stable locks — must serialize with
        [Fs_compat.try_with_append_path_mutex], never [File_lock_eio]). *)
  let report =
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let protected_segments_opt =
      match Unix.lstat keepers_dir with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some []
      | _ ->
        (match Keeper_microvm_declared_guests.read ~base_path with
         | Error _ -> None
         | Ok declarations ->
           (match Keeper_microvm_declared_guests.protected_keeper_names declarations with
            | None -> None
            | Some names ->
              let segments =
                List.concat_map
                  (fun name ->
                     [ name; Workspace_utils_backend_setup.sanitize_namespace_segment name ])
                  names
              in
              Some segments))
    in
    match protected_segments_opt with
    | None -> report
    | Some protected_segments ->
      List.fold_left
        (fun acc dirname ->
           let dir = Filename.concat masc_root dirname in
           match list_dir_entries_nofollow dir with
           | Error _ -> acc
           | Ok entries ->
             List.fold_left
               (fun acc name ->
                  if Filename.check_suffix name ".jsonl.lock"
                  then (
                    let keeper_segment = Filename.chop_suffix name ".jsonl.lock" in
                    if keeper_segment = "" || List.mem keeper_segment protected_segments
                    then { acc with kept_target_present = acc.kept_target_present + 1 }
                    else
                      let target_file = Filename.concat dir (keeper_segment ^ ".jsonl") in
                      let toml_file = Filename.concat keepers_dir (keeper_segment ^ ".toml") in
                      record_private_jsonl_lock_outcome
                        acc
                        (Fs_compat.unlink_private_jsonl_stable_lock_if_unheld
                           ~data_path:target_file
                           ~target_absent:(fun () ->
                             path_is_absent target_file && path_is_absent toml_file)))
                  else acc)
               acc
               entries)
        report
        [ Keeper_board_attention_candidate.dirname
        ; Keeper_board_attention_partition.dirname
        ]
  in
  (* 3. artifact_drafts/<id>.json.lock (Fs_compat private JSONL stable lock) *)
  let report =
    let dir = Filename.concat masc_root Artifact_draft_store.dirname in
    match list_dir_entries_nofollow dir with
    | Error _ -> report
    | Ok entries ->
      List.fold_left
        (fun acc name ->
           if Filename.check_suffix name ".json.lock"
           then (
             let base = Filename.chop_suffix name ".lock" in
             let target_file = Filename.concat dir base in
             record_private_jsonl_lock_outcome
               acc
               (Fs_compat.unlink_private_jsonl_stable_lock_if_unheld
                  ~data_path:target_file
                  ~target_absent:(fun () -> path_is_absent target_file)))
           else acc)
        report
        entries
  in
  (* 4. traces/<session>.checkpoint.lock (File_lock_eio-owned) *)
  let report =
    let traces_dir = Filename.concat masc_root Workspace_init.traces_dirname in
    match list_dir_entries_nofollow traces_dir with
    | Error _ -> report
    | Ok entries ->
      List.fold_left
        (fun acc name ->
           if Filename.check_suffix name ".checkpoint.lock"
           then (
             let session = Filename.chop_suffix name ".checkpoint.lock" in
             if session = ""
             then acc
             else
               let lock_path = Filename.concat traces_dir name in
               let target_path = Filename.concat traces_dir session in
               record_lock_outcome
                 acc
                 (File_lock_eio.unlink_if_unheld
                    ~lock_path
                    ~target_absent:(fun () -> path_is_absent target_path)))
           else acc)
        report
        entries
  in
  (* 4b. verifications/<id>.json.lock (File_lock_eio-owned) *)
  let report =
    let verif_dir =
      Filename.concat masc_root Workspace_verification_store.verifications_dirname
    in
    match list_dir_entries_nofollow verif_dir with
    | Error _ -> report
    | Ok entries ->
      List.fold_left
        (fun acc name ->
           if Filename.check_suffix name ".json.lock"
           then (
             let base = Filename.chop_suffix name ".lock" in
             if base = ".json"
             then acc
             else
               let lock_path = Filename.concat verif_dir name in
               let target_path = Filename.concat verif_dir base in
               record_lock_outcome
                 acc
                 (File_lock_eio.unlink_if_unheld
                    ~lock_path
                    ~target_absent:(fun () -> path_is_absent target_path)))
           else acc)
        report
        entries
  in
  let locks_dir = Filename.concat masc_root Config_dir_resolver.locks_dirname in
  let locks_dir_is_real =
    match Unix.lstat locks_dir with
    | stat -> stat.Unix.st_kind = Unix.S_DIR
    | exception Unix.Unix_error _ -> false
  in
  if not locks_dir_is_real
  then report
  else (
    let is_safe_leaf name =
      name <> "" && name <> "." && name <> ".." && not (String.contains name '/')
    in
    (* 5. locks/agents/<target>.fence (File_lock_eio-owned durable lease fence) *)
    let report =
      let locks_agents_dir =
        Filename.concat locks_dir Workspace_utils_paths_backend.agents_dirname
      in
      let agents_dir =
        Filename.concat masc_root Workspace_utils_paths_backend.agents_dirname
      in
      match list_dir_entries_nofollow locks_agents_dir with
      | Error _ -> report
      | Ok entries ->
        List.fold_left
          (fun acc name ->
             if Filename.check_suffix name ".fence"
             then (
               let target_name = Filename.chop_suffix name ".fence" in
               if not (is_safe_leaf target_name)
               then acc
               else
                 let lock_path = Filename.concat locks_agents_dir name in
                 let target_path = Filename.concat agents_dir target_name in
                 let lease_path = Filename.concat locks_agents_dir target_name in
                 record_lock_outcome
                   acc
                   (File_lock_eio.unlink_if_unheld
                      ~lock_path
                      ~target_absent:(fun () ->
                        path_is_absent target_path && path_is_absent lease_path)))
             else acc)
          report
          entries
    in
    (* 6. locks/runs/<id> (File_lock_eio-owned durable lease fences and empty
          orphan directories when runs/<id> does not exist) *)
    let locks_runs_dir = Filename.concat locks_dir Run_eio.runs_dirname in
    let runs_dir = Filename.concat masc_root Run_eio.runs_dirname in
    let sweep_run_lock_file ~target_run ~parent_dir acc child =
      let suffix_opt =
        if Filename.check_suffix child ".fence"
        then Some ".fence"
        else if Filename.check_suffix child ".lock"
        then Some ".lock"
        else None
      in
      match suffix_opt with
      | None -> acc
      | Some suffix ->
        let base = Filename.chop_suffix child suffix in
        if not (is_safe_leaf base)
        then acc
        else
          let lock_path = Filename.concat parent_dir child in
          let lease_path = Filename.concat parent_dir base in
          record_lock_outcome
            acc
            (File_lock_eio.unlink_if_unheld
               ~lock_path
               ~target_absent:(fun () ->
                 path_is_absent target_run && path_is_absent lease_path))
    in
    match list_dir_entries_nofollow locks_runs_dir with
    | Error _ -> report
    | Ok entries ->
      List.fold_left
        (fun acc entry_name ->
           if not (is_safe_leaf entry_name)
           then acc
           else (
             let lock_entry = Filename.concat locks_runs_dir entry_name in
             match Unix.lstat lock_entry with
             | exception Unix.Unix_error (Unix.ENOENT, _, _) -> acc
             | exception Unix.Unix_error _ -> { acc with failed = acc.failed + 1 }
             | stat ->
               (match stat.Unix.st_kind with
                | Unix.S_DIR ->
                  let target_run = Filename.concat runs_dir entry_name in
                  if not (path_is_absent target_run)
                  then { acc with kept_target_present = acc.kept_target_present + 1 }
                  else (
                    match list_dir_entries_nofollow lock_entry with
                    | Error _ -> { acc with failed = acc.failed + 1 }
                    | Ok children ->
                      let acc =
                        List.fold_left
                          (sweep_run_lock_file ~target_run ~parent_dir:lock_entry)
                          acc
                          children
                      in
                      if path_is_absent target_run
                      then (
                        match list_dir_entries_nofollow lock_entry with
                        | Ok [] ->
                          (match Unix.lstat lock_entry with
                           | s when s.Unix.st_kind = Unix.S_DIR ->
                             (match Unix.rmdir lock_entry with
                              | () ->
                                if children = []
                                then { acc with removed = acc.removed + 1 }
                                else acc
                              | exception
                                  Unix.Unix_error
                                    ((Unix.ENOENT | Unix.ENOTEMPTY | Unix.EEXIST), _, _) ->
                                acc
                              | exception Unix.Unix_error _ ->
                                { acc with failed = acc.failed + 1 })
                           | _ -> acc
                           | exception Unix.Unix_error _ -> acc)
                        | Ok (_ :: _) -> acc
                        | Error _ -> { acc with failed = acc.failed + 1 })
                      else acc)
                | Unix.S_REG ->
                  let suffix_opt =
                    if Filename.check_suffix entry_name ".fence"
                    then Some ".fence"
                    else if Filename.check_suffix entry_name ".lock"
                    then Some ".lock"
                    else None
                  in
                  (match suffix_opt with
                   | None -> acc
                   | Some suffix ->
                     let base = Filename.chop_suffix entry_name suffix in
                     if not (is_safe_leaf base)
                     then acc
                     else
                       let target_run = Filename.concat runs_dir base in
                       sweep_run_lock_file ~target_run ~parent_dir:locks_runs_dir acc entry_name)
                | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> acc)))
        report
        entries)
;;

type temp_orphan_sweep_report =
  { removed_files : int
  ; removed_dirs : int
  ; skipped_live : int
  ; failed : int
  }

type temp_entry_class =
  | Temp_pid_dir of int
  | Temp_pid_file of int
  | Temp_aged_dir
  | Temp_aged_file
  | Temp_aged_any
  | Temp_unrelated

let parse_positive_pid_after ~prefix ~sep ~suffix name =
  if String.starts_with ~prefix name && String.ends_with ~suffix name
  then (
    let plen = String.length prefix in
    let slen = String.length suffix in
    let body_len = String.length name - plen - slen in
    if body_len <= 1
    then None
    else (
      let body = String.sub name plen body_len in
      match String.index_opt body sep with
      | Some idx when idx > 0 ->
        let pid_str = String.sub body 0 idx in
        if String.for_all (fun c -> c >= '0' && c <= '9') pid_str
        then (
          match int_of_string_opt pid_str with
          | Some pid when pid > 0 -> Some pid
          | Some _ | None -> None)
        else None
      | Some _ | None -> None))
  else None
;;

let classify_temp_entry name =
  match parse_positive_pid_after ~prefix:"masc-completion-review-" ~sep:'-' ~suffix:"" name with
  | Some pid -> Temp_pid_dir pid
  | None ->
    (match parse_positive_pid_after ~prefix:"masc-agy-acp-" ~sep:'-' ~suffix:"" name with
     | Some pid -> Temp_pid_dir pid
     | None ->
       (match parse_positive_pid_after ~prefix:"masc-claude-system-" ~sep:'-' ~suffix:".txt" name with
        | Some pid -> Temp_pid_file pid
        | None ->
          (match
             parse_positive_pid_after ~prefix:"masc_process_eio_stderr_" ~sep:'_' ~suffix:".tmp" name
           with
           | Some pid -> Temp_pid_file pid
           | None ->
             (* Untagged [masc-agy-acp-*] dirs may belong to long-lived persistent
                ACP children (>24h) whose static config files are never rewritten,
                so only PID-tagged [masc-agy-acp-<pid>-*] dirs are reclaimed here. *)
             if String.starts_with ~prefix:"masc-antigravity-usage-" name
             then Temp_aged_any
             else if String.starts_with ~prefix:"masc-completion-review-" name
             then Temp_aged_dir
             else if String.starts_with ~prefix:"masc-claude-system-" name
                     && String.ends_with ~suffix:".txt" name
             then Temp_aged_file
             else if String.starts_with ~prefix:"masc_process_eio_stderr" name
                     && String.ends_with ~suffix:".tmp" name
             then Temp_aged_file
             else Temp_unrelated)))
;;

let sweep_stale_temp_orphans
      ?(temp_dir = Filename.get_temp_dir_name ())
      ?(min_age_seconds = Masc_time_constants.day)
      ?(is_pid_alive = Keeper_sandbox_runtime.pid_alive)
      ?now
      ()
  =
  let init = { removed_files = 0; removed_dirs = 0; skipped_live = 0; failed = 0 } in
  (* NDT-OK: temp artifact age retention is wall-clock mtime based. *)
  let now = match now with Some ts -> ts | None -> Unix.gettimeofday () in
  let cutoff = now -. Float.max 0.0 min_age_seconds in
  let my_pid = Unix.getpid () in
  let expected_uid = Unix.geteuid () in
  match list_dir_entries_nofollow temp_dir with
  | Error _ -> init
  | Ok entries ->
    List.fold_left
      (fun acc name ->
         let entry_class = classify_temp_entry name in
         match entry_class with
         | Temp_unrelated -> acc
         | Temp_pid_dir pid | Temp_pid_file pid ->
           if pid = my_pid || is_pid_alive pid
           then { acc with skipped_live = acc.skipped_live + 1 }
           else (
             let path = Filename.concat temp_dir name in
             match Unix.lstat path with
             | exception Unix.Unix_error _ -> acc
             | stat when stat.Unix.st_uid <> expected_uid -> acc
             | stat ->
               (match entry_class, stat.Unix.st_kind with
                | Temp_pid_dir _, Unix.S_DIR ->
                  (match remove_owned_tree_nofollow ~expected_uid path with
                   | Ok () -> { acc with removed_dirs = acc.removed_dirs + 1 }
                   | Error _ -> { acc with failed = acc.failed + 1 })
                | Temp_pid_file _, Unix.S_REG ->
                  (match remove_owned_tree_nofollow ~expected_uid path with
                   | Ok () -> { acc with removed_files = acc.removed_files + 1 }
                   | Error _ -> { acc with failed = acc.failed + 1 })
                | (Temp_pid_dir _ | Temp_pid_file _ | Temp_aged_dir | Temp_aged_file | Temp_aged_any | Temp_unrelated),
                  (Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK) ->
                  acc))
         | Temp_aged_dir | Temp_aged_file | Temp_aged_any ->
           let path = Filename.concat temp_dir name in
           (match Unix.lstat path with
            | exception Unix.Unix_error _ -> acc
            | stat when stat.Unix.st_uid <> expected_uid -> acc
            | stat ->
              let st_kind = stat.Unix.st_kind in
              let kind_matches =
                match entry_class, st_kind with
                | Temp_aged_dir, Unix.S_DIR -> true
                | Temp_aged_file, Unix.S_REG -> true
                | Temp_aged_any, (Unix.S_DIR | Unix.S_REG) -> true
                | (Temp_aged_dir | Temp_aged_file | Temp_aged_any | Temp_pid_dir _ | Temp_pid_file _ | Temp_unrelated),
                  (Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK) ->
                  false
              in
              if not kind_matches
              then acc
              else (
                match tree_newest_mtime_nofollow ~expected_uid path with
                | None -> { acc with skipped_live = acc.skipped_live + 1 }
                | Some newest when newest > cutoff ->
                  { acc with skipped_live = acc.skipped_live + 1 }
                | Some _ ->
                  (match remove_owned_tree_nofollow ~expected_uid path with
                   | Ok () ->
                     (match st_kind with
                      | Unix.S_DIR -> { acc with removed_dirs = acc.removed_dirs + 1 }
                      | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
                        { acc with removed_files = acc.removed_files + 1 })
                   | Error _ -> { acc with failed = acc.failed + 1 }))))
      init
      entries
;;

type stale_current_task_sweep_report =
  { removed_legacy_root : bool
  ; removed_stale_pointers : int
  ; kept_active_pointers : int
  ; skipped_backlog_unavailable : bool
  ; failed : int
  }

type regular_file_identity =
  { dev : int
  ; ino : int
  ; size : int
  ; mtime : float
  ; ctime : float
  }

let identity_of_stat (stat : Unix.stats) =
  { dev = stat.Unix.st_dev
  ; ino = stat.Unix.st_ino
  ; size = stat.Unix.st_size
  ; mtime = stat.Unix.st_mtime
  ; ctime = stat.Unix.st_ctime
  }
;;

let same_regular_file_identity a b =
  a.dev = b.dev
  && a.ino = b.ino
  && a.size = b.size
  && Float.equal a.mtime b.mtime
  && Float.equal a.ctime b.ctime
;;

let max_atomic_replace_retries = 16 ;;

let read_regular_owned_file_with_identity_nofollow ~expected_uid path =
  let rec attempt n =
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> `Absent
    | exception Unix.Unix_error _ -> `Failed
    | stat1 ->
      (match stat1.Unix.st_kind with
       | Unix.S_REG when stat1.Unix.st_uid = expected_uid ->
         let outcome =
           match
             Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0
           with
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> `Absent
           | exception Unix.Unix_error _ -> `Failed
           | fd ->
             let ch =
               try Unix.in_channel_of_descr fd with
               | exn ->
                 let backtrace = Printexc.get_raw_backtrace () in
                 (try Unix.close fd with
                  | Unix.Unix_error _ -> ());
                 Printexc.raise_with_backtrace exn backtrace
             in
             Fun.protect
               ~finally:(fun () -> close_in_noerr ch)
               (fun () ->
                  try
                    let fstat = Unix.fstat fd in
                    match fstat.Unix.st_kind with
                    | Unix.S_REG when fstat.Unix.st_uid = expected_uid ->
                      if fstat.Unix.st_dev = stat1.Unix.st_dev
                         && fstat.Unix.st_ino = stat1.Unix.st_ino
                      then `Ok (identity_of_stat fstat, In_channel.input_all ch)
                      else (
                        match Unix.lstat path with
                        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> `Absent
                        | exception Unix.Unix_error _ -> `Failed
                        | stat2 ->
                          (match stat2.Unix.st_kind with
                           | Unix.S_REG when stat2.Unix.st_uid = expected_uid ->
                             if stat2.Unix.st_dev = fstat.Unix.st_dev
                                && stat2.Unix.st_ino = fstat.Unix.st_ino
                             then
                               `Ok (identity_of_stat fstat, In_channel.input_all ch)
                             else `Retry_atomic_replace
                           | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR
                           | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
                             `Skipped_non_regular_or_unowned))
                    | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR
                    | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
                      `Skipped_non_regular_or_unowned
                  with
                  | Unix.Unix_error (Unix.ENOENT, _, _) -> `Absent
                  | Unix.Unix_error _ | Sys_error _ | End_of_file -> `Failed)
         in
         (match outcome with
          | `Retry_atomic_replace ->
            if n >= max_atomic_replace_retries
            then `Failed
            else (
              Thread.yield ();
              attempt (n + 1))
          | `Absent -> `Absent
          | `Skipped_non_regular_or_unowned -> `Skipped_non_regular_or_unowned
          | `Failed -> `Failed
          | `Ok v -> `Ok v)
       | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK
       | Unix.S_FIFO | Unix.S_SOCK -> `Skipped_non_regular_or_unowned)
  in
  attempt 0
;;

let read_active_backlog_task_ids ~expected_uid backlog_path =
  match read_regular_owned_file_with_identity_nofollow ~expected_uid backlog_path with
  | `Absent | `Skipped_non_regular_or_unowned | `Failed -> None
  | `Ok (_id, raw) ->
    (try
       let json = Yojson.Safe.from_string raw in
       match Masc_domain.backlog_of_yojson json with
       | Error _ -> None
       | Ok backlog ->
         Some
           (List.fold_left
              (fun acc (task : Masc_domain.task) ->
                 match task.Masc_domain.task_status with
                 | Masc_domain.Todo
                 | Masc_domain.Claimed _
                 | Masc_domain.InProgress _
                 | Masc_domain.AwaitingVerification _ ->
                   Set_util.StringSet.add task.Masc_domain.id acc
                 | Masc_domain.Done _ | Masc_domain.Cancelled _ -> acc)
              Set_util.StringSet.empty
              backlog.Masc_domain.tasks)
     with
     | Yojson.Json_error _ -> None)
;;

let sweep_stale_current_tasks ~base_path =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let expected_uid = Unix.geteuid () in
  let legacy_root_path = Filename.concat masc_root "current_task" in
  let removed_legacy_root, failed =
    Task.Planning_eio.with_pointer_lock legacy_root_path (fun () ->
      match Unix.lstat legacy_root_path with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false, 0
      | exception Unix.Unix_error _ -> false, 1
      | stat ->
        (match stat.Unix.st_kind with
         | Unix.S_REG when stat.Unix.st_uid = expected_uid ->
           let id0 = identity_of_stat stat in
           (match Unix.lstat legacy_root_path with
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false, 0
            | exception Unix.Unix_error _ -> false, 1
            | stat2 ->
              (match stat2.Unix.st_kind with
               | Unix.S_REG
                 when stat2.Unix.st_uid = expected_uid
                      && same_regular_file_identity (identity_of_stat stat2) id0 ->
                 (match Unix.unlink legacy_root_path with
                  | () -> true, 0
                  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false, 0
                  | exception Unix.Unix_error _ -> false, 1)
               | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK
               | Unix.S_FIFO | Unix.S_SOCK -> false, 0))
         | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK
         | Unix.S_FIFO | Unix.S_SOCK -> false, 0))
  in
  let base_report =
    { removed_legacy_root
    ; removed_stale_pointers = 0
    ; kept_active_pointers = 0
    ; skipped_backlog_unavailable = false
    ; failed
    }
  in
  let current_tasks_dir = Filename.concat masc_root Common.current_tasks_dirname in
  match Unix.lstat current_tasks_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> base_report
  | exception Unix.Unix_error _ -> { base_report with failed = base_report.failed + 1 }
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_DIR when stat.Unix.st_uid = expected_uid ->
       (* Step 1: snapshot candidate pointer identities BEFORE reading backlog.json
          so any pointer created after this snapshot is never unlinked by this sweep. *)
       (match list_dir_entries_nofollow current_tasks_dir with
        | Error _ -> { base_report with failed = base_report.failed + 1 }
        | Ok entries ->
          let candidates_rev, pre_scan_failed =
            List.fold_left
              (fun (cands, fail_count) name ->
                 if not (is_lowercase_sha256_hex name)
                 then cands, fail_count
                 else (
                   let path = Filename.concat current_tasks_dir name in
                   match Unix.lstat path with
                   | exception Unix.Unix_error (Unix.ENOENT, _, _) -> cands, fail_count
                   | exception Unix.Unix_error _ -> cands, fail_count + 1
                   | pstat ->
                     (match pstat.Unix.st_kind with
                      | Unix.S_REG when pstat.Unix.st_uid = expected_uid ->
                        (path, identity_of_stat pstat) :: cands, fail_count
                      | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK
                      | Unix.S_FIFO | Unix.S_SOCK -> cands, fail_count)))
              ([], 0)
              entries
          in
          let candidates = List.rev candidates_rev in
          let initial_report =
            { base_report with failed = base_report.failed + pre_scan_failed }
          in
          let backlog_path =
            Filename.concat
              (Filename.concat masc_root Workspace_utils_paths_backend.tasks_dirname)
              "backlog.json"
          in
          (* Step 2: initial primary backlog read. *)
          (match read_active_backlog_task_ids ~expected_uid backlog_path with
           | None -> { initial_report with skipped_backlog_unavailable = true }
           | Some initial_active_ids ->
             (* Step 3: per-candidate locked re-verification of pointer identity,
                content, and backlog state immediately before unlink. *)
             let cached_active_ids = ref initial_active_ids in
             List.fold_left
               (fun acc (path, init_id) ->
                  if acc.skipped_backlog_unavailable
                  then acc
                  else
                    Task.Planning_eio.with_pointer_lock path (fun () ->
                      match
                        read_regular_owned_file_with_identity_nofollow ~expected_uid path
                      with
                      | `Absent | `Skipped_non_regular_or_unowned -> acc
                      | `Failed -> { acc with failed = acc.failed + 1 }
                      | `Ok (cur_id, raw) ->
                        if not (same_regular_file_identity cur_id init_id)
                        then
                          { acc with kept_active_pointers = acc.kept_active_pointers + 1 }
                        else (
                          let task_id = String.trim raw in
                          if task_id <> ""
                             && Set_util.StringSet.mem task_id !cached_active_ids
                          then
                            { acc with
                              kept_active_pointers = acc.kept_active_pointers + 1
                            }
                          else (
                            match
                              read_active_backlog_task_ids ~expected_uid backlog_path
                            with
                            | None ->
                              { acc with skipped_backlog_unavailable = true }
                            | Some fresh_active_ids ->
                              cached_active_ids := fresh_active_ids;
                              if task_id <> ""
                                 && Set_util.StringSet.mem task_id fresh_active_ids
                              then
                                { acc with
                                  kept_active_pointers = acc.kept_active_pointers + 1
                                }
                              else (
                                match Unix.lstat path with
                                | exception Unix.Unix_error (Unix.ENOENT, _, _) -> acc
                                | exception Unix.Unix_error _ ->
                                  { acc with failed = acc.failed + 1 }
                                | st ->
                                  (match st.Unix.st_kind with
                                   | Unix.S_REG when st.Unix.st_uid = expected_uid ->
                                     if not
                                          (same_regular_file_identity
                                             (identity_of_stat st)
                                             cur_id)
                                     then
                                       { acc with
                                         kept_active_pointers =
                                           acc.kept_active_pointers + 1
                                       }
                                     else (
                                       match Unix.unlink path with
                                       | () ->
                                         { acc with
                                           removed_stale_pointers =
                                             acc.removed_stale_pointers + 1
                                         }
                                       | exception
                                           Unix.Unix_error (Unix.ENOENT, _, _) -> acc
                                       | exception Unix.Unix_error _ ->
                                         { acc with failed = acc.failed + 1 })
                                   | Unix.S_REG | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR
                                   | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> acc))))))
               initial_report
               candidates))
     | Unix.S_DIR | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK
     | Unix.S_FIFO | Unix.S_SOCK ->
       { base_report with failed = base_report.failed + 1 })
;;

let startup_sweep_orphan_hygiene (state : Mcp_server.server_state) =
  let config = Mcp_server.workspace_config state in
  let base_path = config.base_path in
  let days = Env_config_runtime_services.Maintenance.jsonl_retention_days () in
  let atomic, locks, current_tasks, shutdown_res, verifier_res, addon_body_scopes_res, temp =
    Systhread_host.run ~label:"orphan-hygiene-sweep" (fun () ->
      let atomic = sweep_atomic_orphans ~base_path in
      let locks = sweep_stale_durable_locks ~base_path in
      let current_tasks = sweep_stale_current_tasks ~base_path in
      let shutdown_res =
        Keeper_shutdown_store.prune_terminal_and_empty_dirs
          ~config
          ~older_than_seconds:(float_of_int days *. Masc_time_constants.day)
          ()
      in
      let verifier_res = prune_settled_verifier_executions ~base_path ~days () in
      let addon_body_scopes_res =
        let masc_dir = Common.masc_dir_from_base_path ~base_path in
        let store =
          Lane_addon_store.create ~root:(Lane_addon_store.directory ~masc_dir)
        in
        Lane_addon_store.prune_empty_tool_request_body_scopes store
      in
      let temp = sweep_stale_temp_orphans () in
      atomic, locks, current_tasks, shutdown_res, verifier_res, addon_body_scopes_res, temp)
  in
  let shutdown_ops, shutdown_dirs =
    match shutdown_res with
    | Ok report -> report.pruned_operations, report.pruned_empty_dirs
    | Error err ->
      Log.Server.warn
        "startup orphan hygiene: shutdown operation prune skipped: %s"
        (Keeper_shutdown_store.error_to_string err);
      0, 0
  in
  let verifier_dirs =
    match verifier_res with
    | Ok count -> count
    | Error detail ->
      Log.Server.warn
        "startup orphan hygiene: verifier-executions prune skipped: %s"
        detail;
      0
  in
  let addon_empty_body_scopes =
    match addon_body_scopes_res with
    | Ok count -> count
    | Error detail ->
      Log.Server.warn
        "startup orphan hygiene: addon empty body scopes prune skipped: %s"
        detail;
      0
  in
  List.iter
    (fun failure ->
       Log.Server.warn
         "startup orphan hygiene: atomic orphan failure: %s"
         (Fs_compat.atomic_orphan_cleanup_failure_to_string failure))
    atomic.failures;
  Log.Server.info
    "startup orphan hygiene: atomic_deleted=%d atomic_preserved=%d atomic_failures=%d \
     locks_removed=%d locks_kept_held=%d locks_failed=%d \
     current_tasks_legacy=%b current_tasks_removed=%d current_tasks_kept=%d \
     shutdown_ops=%d shutdown_dirs=%d \
     verifier_exec_dirs=%d addon_empty_body_scopes=%d temp_files=%d temp_dirs=%d temp_skipped_live=%d temp_failed=%d"
    atomic.deleted
    atomic.preserved
    (List.length atomic.failures)
    locks.removed
    locks.kept_held
    locks.failed
    current_tasks.removed_legacy_root
    current_tasks.removed_stale_pointers
    current_tasks.kept_active_pointers
    shutdown_ops
    shutdown_dirs
    verifier_dirs
    addon_empty_body_scopes
    temp.removed_files
    temp.removed_dirs
    temp.skipped_live
    temp.failed
;;

let start_maintenance ~sw ~task ~run =
  Eio.Fiber.fork ~sw (fun () ->
    let name = task_name task in
    let started_at = Unix.gettimeofday () in
    Log.Server.info "startup maintenance: starting %s" name;
    try
      run ();
      Eio.Fiber.check ();
      Log.Server.info
        "startup maintenance: finished %s elapsed_s=%.3f" name
        (Unix.gettimeofday () -. started_at)
    with
    | Eio.Cancel.Cancelled _ as exn ->
      Log.Server.info "startup maintenance: cancelled %s" name;
      raise exn
    | exn ->
      Log.Server.warn "startup maintenance: %s failed: %s" name
        (Printexc.to_string exn))
;;
