(** Reachability-based garbage collection for retained Lane evidence blobs,
    retained sequence nodes, and unclaimed [native-state] directories.

    No file is deleted by age alone ([no_wall_clock_death]): only digests
    unreachable from live records are eligible for deletion. The grace window
    protects recently staged or renamed files whose referencing record may not
    yet have been atomically published, but callers must still exclude
    concurrent writers from before {!choose} until {!delete} returns.

    A sweep is two calls, so that a caller can read the store long before it
    knows that it may delete. {!choose} reads the records, reads the retained
    files, and chooses and validates what goes; it deletes nothing, and whatever
    fails in it ends the sweep. In {!delete} a pre-unlink identity mismatch,
    validation failure, or [Unix.unlink] error (other than [ENOENT]) stops and
    returns [Error] after any earlier unlinks. Blocking filesystem calls run
    synchronously; call both outside the Eio loop of the server, on a domain of
    its own. Both start other domains and join them before they return, so OCaml
    refuses [Unix.fork] in this process afterwards. *)

type report = {
  kept_files : int;
  protected_in_flight : int;
  deleted_evidence_files : int;
  deleted_sequence_files : int;
  deleted_bytes : int64;
  pruned_shard_dirs : int;
}

type chosen
(** The files that go, and what was counted while they were chosen. *)

val choose :
  ?now:float ->
  ?in_flight_grace_sec:float ->
  ?domains:int ->
  ?go_on:(unit -> (unit, string) result) ->
  lane_addons_root:string ->
  unit ->
  (chosen, string) result
(** Walk every top-level entry below [lane_addons_root] except [evidence],
    [sequences], and [native-state] to collect 64-lowercase-hex SHA-256
    substrings, close them transitively through matching JSON files in
    [evidence/] and [sequences/] (both sharded and flat layouts), then choose
    the unreachable matching retained files whose [st_mtime] is older than
    [now -. in_flight_grace_sec] (default [in_flight_grace_sec = 300.0]).
    {!Reference_sweep_laws.verdicts} says which files these are
    ([proofs/reference_sweep]).

    A digest that only a worker's own files in [native-state] hold, or only a
    caller outside the store, protects nothing here. Evidence that the host
    promises to keep for either of them needs a record of its own
    ({!Lane_addon_store.preserve}).

    The whole store is read once, on [domains] domains with the calling one
    (default: one for each core). [go_on] is asked before each file that is read,
    on the domain that has the file. Its [Error] ends the reading and comes back
    (default: always [Ok]).

    Callers must exclude concurrent writers until {!delete} returns:
    [in_flight_grace_sec] only protects newly written files by [st_mtime], not a
    pre-existing old blob referenced by a live record that is published after the
    records were read. The server does it in [Server_lane_evidence_sweep].

    Chooses nothing when [lane_addons_root] does not exist. Rejects
    non-finite [now], negative or non-finite [in_flight_grace_sec], unreadable
    directories or files, an entry that is gone since it was listed (evidence that
    is read through the store can move from its area into a shard), symlinks and
    special files ([S_CHR], [S_BLK], [S_FIFO], [S_SOCK]) in the
    live area and in retained [evidence/]/[sequences/] directories (including
    shard directories), and unreachable multi-hardlink files or files not owned
    by [Unix.geteuid ()]. *)

val delete :
  ?domains:int ->
  ?go_on:(unit -> (unit, string) result) ->
  chosen ->
  (report, string) result
(** Deletes the chosen files, and prunes the 2-hex shard subdirectories that this
    empties. A file that was written since stays ([protected_in_flight]).
    [domains] and [go_on] are those of {!choose}: [go_on] is asked before each
    file, and its [Error] ends the deletion and comes back. *)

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
