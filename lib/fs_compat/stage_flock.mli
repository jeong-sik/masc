(** Open-file-description [flock(2)] liveness probes for staging files. *)

val try_lock_exclusive_fd : Unix.file_descr -> bool
(** Acquire a non-blocking exclusive [flock] on [fd]. *)

val lock_exclusive_fd : Unix.file_descr -> path:string -> unit
(** Acquire a non-blocking exclusive [flock] on [fd], raising [Unix.Unix_error]
    with [path] when the OS refuses or contends the open-file-description lock. *)

val is_path_flocked : string -> bool
(** [true] when [path] is an existing regular file with an active [flock]
    held on another open-file description (in this or another process).
    Probing never releases an existing holder's lock. *)

val is_path_exclusively_flocked : string -> bool
(** Probe with a nonblocking shared lock. Other readers, including concurrent
    probes, do not count as an exclusive owner. *)

val reclaim_sibling : directory:Unix.file_descr -> leaf:Capability_leaf.t -> bool
(** For a reserved staging name in a pinned directory only. Reclaim a single
    link owned by the current uid under a nonblocking descriptor lock. Also
    return [true] if the name has gone away. A locked stage or a different
    file at the second observation is left alone. *)
