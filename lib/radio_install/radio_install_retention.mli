(** Reclaim old, unreferenced radio packages under the publication lock. *)

val managed_directory : owner_uid:int -> Unix.stats -> bool
(** Only an actual directory controlled by this owner can be reused as a
    published package or removed when its retention period ends. *)

val release_name_for_path : target:string -> releases:string -> string option
(** Find the first child of [releases] containing [target] if the child is
    a lower-case SHA-256 name. Accept the package's own path and the public
    link to it, even when a file beneath the package is missing. *)

val prune_after_promotion :
  workspace:string -> installation:string -> releases:string -> declaration:string ->
  active_digest:string -> data_dir:string option -> keep_releases:int -> Yojson.Safe.t
(** Call only after a manual publication, while still holding the lock.
    Keep the current digest, declared and symlinked versions, and the
    [keep_releases] newest eligible directories per release store. A station
    release is eligible only for the declaration named in its immutable
    retention record. Recompute its digest before removal. Old unscoped
    packages stay readable by any former configuration. Only
    the default declaration manages public receivers and the previous
    archive. Retire it only after the public link points to [releases].
    Return [pruned_releases], [previous_archive_removed] and [errors].
    An unsafe declaration stops cleanup without changing the publication. *)
