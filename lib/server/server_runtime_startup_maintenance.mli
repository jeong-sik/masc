val prune_flat_jsonl_older_than : days:int -> string -> int
(** Flat-file mtime retention under an absolute physical directory spelling.
    Root links are refused; production passes use a held runtime root. *)

val prune_shared_jsonl_stores :
  days:int -> masc_root:string -> int
(** Prune every shared retention-covered JSONL store in one fold: the
    date-split stores of {!Dated_jsonl.Store.all} by their own rules (with
    [days] as the operator window), then by mtime the flat [logs/] files
    ([.jsonl], [.jsonl.<n>], [.log], [.log.<n>]) recursively to bounded depth
    (removing owner-owned empty child directories under [logs/], never [logs/]
    itself), keeper-scoped trajectories and [keeper_chat_events], flat
    [messages/] JSON files, and each Keeper's flat JSONL stores
    ([keepers/<name>/raw-traces], one file per turn, and
    [keepers/<name>/runtime-manifests], one rotated file per trace).
    [masc_root] is [<base>/.masc]. Both the startup pass and the 24h
    periodic pass call exactly this function so the covered-store set cannot
    drift. One admitted
    physical runtime-root descriptor owns all traversal and unlink operations;
    configured BasePath aliases are resolved before that binding, while runtime
    root/descendant links are refused or skipped. This is per-pass containment,
    not boot-pinned root continuity. Each Keeper whose turn-record day files
    it removed is told to {!Keeper_memory_health_input}: the Keeper's memory
    health row reads the newest of them. A pass that removed patchbay passage
    day files announces {!Workspace_dataset_event.Patchbay} once: the rack
    counts the passage lines. Returns the number of files removed.
    Exposed for unit tests. *)

type jsonl_prune_outcome = {
  pruned : int;  (** Files removed. *)
  days : int;  (** The window this pass used. *)
}

val prune_jsonl_at_resolved_window : base_path:string -> jsonl_prune_outcome
(** One prune of {!prune_shared_jsonl_stores} under [<base_path>/.masc] at
    the window [maintenance.jsonl_retention_days] gives
    ({!Env_config_runtime_services.Maintenance.jsonl_retention_days}). The
    startup pass and the 24h periodic pass both call this, so neither can
    read a different window. *)

val startup_prune_jsonl : Mcp_server.server_state -> unit
(** Run one retention pass. Exceptions, including cancellation, propagate to
    the owning maintenance runner for observation and isolation. *)

val startup_sweep_microvm_guests : Mcp_server.server_state -> unit
(** Collect abandoned guests with the runtime lifecycle lock. Failure is
    logged without failing server readiness. *)

val startup_count_superseded_lanes : Mcp_server.server_state -> unit
(** Log one {!Lane_addon_superseded_census} line: the bytes of the retained
    Lane instances {!Lane_addon_superseded.plan} finds eligible for deletion,
    of the ones it keeps, and of [observations]. Sizes are read on a worker
    domain. Moves and deletes nothing. *)

type review_prune =
  { removed_reviews : int  (** Attempts whose record was removed. *)
  ; left : string list  (** What should have gone and is still there, with why. *)
  }

val prune_finished_verifier_reviews :
  ?now:float -> base_path:string -> days:int -> unit -> (review_prune, string) result
(** Remove the completion reviews that ended more than [days] days ago
    ({!Verifier_review_owner.remove_over}), each with its
    [<base_path>/.masc/verifier-executions/<digest>] folder. Reads only the
    records whose file is that old, and no request body. *)

val prune_settled_verifier_executions :
  ?now:float ->
  base_path:string ->
  days:int ->
  unit ->
  (int, string) result
(** Remove aged [<base_path>/.masc/verifier-executions/<digest>] directories
    whose digest is no longer referenced by any live [verifier-reviews] owner
    record and whose entire tree is strictly older than [days]. A directory
    whose request body is still in the store is kept without reading a record.
    When every directory has its body, no review record is read. Otherwise it
    fails closed without deleting anything if live review records cannot be
    read or if any symlink is encountered. *)

val sweep_atomic_orphans :
  base_path:string -> Fs_compat.atomic_orphan_cleanup_report
(** Run {!Fs_compat.cleanup_atomic_orphans} on [.masc/] roots with
    [unlink_private_jsonl_stages:true] (removing dead un-flocked
    [.private_jsonl_*.stage] files while preserving live flocked writers) and
    [recovery_parent] set to the classified [fs-publication-recovery] root so
    no unclassified [.masc/.recovered] directory is created. *)

type stale_lock_sweep_report =
  { removed : int
  ; kept_held : int
  ; kept_target_present : int
  ; failed : int
  }

val sweep_stale_durable_locks : base_path:string -> stale_lock_sweep_report
(** Sweep unheld, target-absent durable [.lock] and [.fence] files across
    [antigravity-*.prepare.lock], [board_attention_candidates/*.jsonl.lock],
    [board_attention_partitions/*.jsonl.lock],
    [artifact_drafts/*.json.lock], [traces/*.checkpoint.lock],
    [verifications/*.json.lock], [locks/agents/*.fence], [locks/runs/*.fence]
    and [locks/runs/<id>/*.fence] using {!File_lock_eio.unlink_if_unheld}.
    Under [locks/] a [.lock] suffix can belong to the lease itself. Only
    coordination fences and empty orphan run directories are candidates.
    Never unlinks a held lock or a lock
    whose target, companion lease record, or declared Keeper still exists. *)

type stale_current_task_sweep_report =
  { removed_stale_pointers : int
  ; kept_active_pointers : int
  ; skipped_backlog_unavailable : bool
  ; failed : int
  }

val sweep_stale_current_tasks : base_path:string -> stale_current_task_sweep_report
(** Remove
    [<base_path>/.masc/current_tasks/<64-hex>] regular pointer files owned by
    the effective UID whose trimmed task ID is empty or not active
    ([Todo | Claimed | InProgress | AwaitingVerification]) in the primary
    [<base_path>/.masc/tasks/backlog.json]. Captures candidate pointer
    identities before reading the backlog so pointers created afterward are
    never unlinked, serializes each unlink under
    {!Task.Planning_eio.with_pointer_lock}, and re-verifies regular-file
    identity ([dev], [ino], [size], [mtime], [ctime]), content, and backlog
    state immediately before unlinking. Fails closed without unlinking on
    identity changes, non-regular or unowned entries, or when the primary
    backlog is absent, non-regular, unowned, unreadable, or undecodable
    ([skipped_backlog_unavailable = true]). Never follows symlinks and never
    consults recovery snapshots. *)

type temp_orphan_sweep_report =
  { removed_dirs : int
  ; skipped_live : int
  ; failed : int
  }

val sweep_stale_temp_orphans :
  ?temp_dir:string ->
  ?is_pid_alive:(int -> bool) ->
  unit ->
  temp_orphan_sweep_report
(** Removes what MASC processes that are gone left in
    {!Runtime_process_folder.private_dir_in} of [temp_dir] (default
    {!Filename.get_temp_dir_name}): a folder that names its process and
    belongs to the effective user. Links, other names and the rest of
    [temp_dir] are not touched. *)

val remove_command_output_files : base_path:string -> unit
(** Removes {!Keeper_execute_output_files.capture_directory}: the output that
    commands were writing when an earlier server stopped, with its secret values
    not yet removed, and the work folders of its document checks. The caller
    holds the workspace and has started none of either. A failure is logged. *)

val sweep_antigravity_folders : config_dir:string option -> base_path:string -> unit
(** Removes what the Antigravity hosts of a server that was killed left in
    their Keepers' folders, the copy of the login among it, and keeps the
    conversations ({!Runtime_antigravity_kept_dir.sweep}). A folder that cannot
    be cleaned is logged. Runs in a fiber. *)

val startup_sweep_orphan_hygiene : Mcp_server.server_state -> unit
(** Run boot-time orphan hygiene (atomic staging orphans, stale durable locks,
    stale current-task pointers, settled shutdown-operation directories,
    settled verifier execution trees, and dead/aged temp artifacts) off the
    main Eio domain. *)

val declared_keeper_names :
  keepers_dir:string -> (string list, string) result
(** The keepers a directory declares: the file names of its [.toml] files that
    are Keeper names ({!Keeper_types_profile_toml.keeper_name_of_toml_path}).
    The files are not read. A missing or unreadable directory is an error, not
    an empty roster. *)

val unknown_system_one_exclusions :
  keepers_dir:string -> (string list, string) result
(** The names in [\[system_one\].excluded_keepers] that {!declared_keeper_names}
    does not list, or the declaration-directory read failure. *)

val report_unknown_system_one_exclusions : base_path:string -> unit
(** One warning per name {!unknown_system_one_exclusions} finds, or one
    directory-read warning without accusing any configured name. Called once
    the runtime table is loaded. *)

val report_unarmed_system_one_destinations : unit -> unit
(** One warning per destination {!System_one_config.unarmed_destinations}
    finds. Called once the runtime table is loaded. *)

type task =
  | Jsonl_retention
  | Microvm_guest_sweep
  | Superseded_lane_census
  | Orphan_hygiene_sweep
  | Evicted_marker_prune

val start_maintenance :
  sw:Eio.Switch.t -> task:task -> run:(unit -> unit) -> unit
(** Fork switch-owned startup maintenance outside the Keeper readiness barrier.
    Logs start, completion, failure, and cancellation; shutdown cancels the
    maintenance fiber. Ordinary failure is observed without failing readiness.
    [task] identifies observations; [run] supplies the work. The microVM
    runtime's protected lifecycle section completes before cancellation takes
    effect and each CLI command retains its timeout. *)
