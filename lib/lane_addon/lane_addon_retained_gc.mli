(** Reachability-based garbage collection for retained Lane evidence blobs,
    retained sequence nodes, and unclaimed [native-state] directories.

    No file is deleted by age alone ([no_wall_clock_death]): only digests
    unreachable from live records are eligible for deletion. The grace window
    protects recently staged or renamed files whose referencing record may not
    yet have been atomically published, but callers must still exclude
    concurrent writers during a sweep.

    Phases 1–3 (mark, transitive closure, and pre-sweep candidate validation)
    fail closed before any deletion happens; in Phase 4, a pre-unlink identity
    mismatch, validation failure, or [Unix.unlink] error (other than [ENOENT])
    stops and returns [Error] after any earlier Phase 4 unlinks. Blocking
    filesystem calls run synchronously; call off the Eio server domain (e.g. via
    [Eio_unix.run_in_systhread]). *)

type report = {
  reachable_digests : int;
  kept_files : int;
  protected_in_flight : int;
  deleted_evidence_files : int;
  deleted_sequence_files : int;
  deleted_bytes : int64;
  pruned_shard_dirs : int;
}

val sweep_unreachable :
  ?now:float ->
  ?in_flight_grace_sec:float ->
  lane_addons_root:string ->
  unit ->
  (report, string) result
(** Walk every top-level entry below [lane_addons_root] except [evidence],
    [sequences], and [native-state] to collect 64-lowercase-hex SHA-256
    substrings, close them transitively through matching JSON files in
    [evidence/] and [sequences/] (both sharded and flat layouts), then delete
    unreachable matching retained files whose [st_mtime] is older than
    [now -. in_flight_grace_sec] (default [in_flight_grace_sec = 300.0]).

    Callers must exclude concurrent writers: [in_flight_grace_sec] only
    protects newly written files by [st_mtime], not a pre-existing old blob
    referenced by a new live record published after the Phase 1 mark.

    Returns a zero report when [lane_addons_root] does not exist. Rejects
    non-finite [now], negative or non-finite [in_flight_grace_sec], unreadable
    directories or files (except [ENOENT] from concurrent settlement/unlink),
    symlinks and special files ([S_CHR], [S_BLK], [S_FIFO], [S_SOCK]) in the
    live area and in retained [evidence/]/[sequences/] directories (including
    shard directories), and unreachable non-regular files, multi-hardlink files,
    or files not owned by [Unix.geteuid ()]. Phases 1–3 fail closed before any
    unlink; Phase 4 pre-unlink identity mismatches or [Unix.unlink] errors
    (other than [ENOENT]) stop and return [Error] after any earlier Phase 4
    unlinks. Empty 2-hex shard subdirectories are pruned after unlinking inside
    them. *)

val prune_unclaimed_native_state :
  lane_addons_root:string ->
  claimed_owners:Lane_addon_worker_state.owner list ->
  (string list, string) result
(** Remove [<lane_addons_root>/native-state/<dir>] directories whose directory
    name [<dir>] does not match {!Lane_addon_worker_state.native_entry_name}
    for any owner in [claimed_owners], returning the removed directory names
    in sorted order.

    Returns [Ok []] when [native-state] does not exist. Refuses symlinks,
    non-directory top-level entries, and entries or descendants not owned by
    [Unix.geteuid ()], failing closed before removing any directory. *)
