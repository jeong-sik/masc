(** Blocking file operations the log and the kept bodies share. A worker is
    single-domain, so these run on its one thread. Every [Unix] failure
    comes back as an [`Io_error] that names the operation and the path. *)

val io : string -> string -> Unix.error -> [> Addon_records_errors.io_error ]
(** [io operation path error] *)

val using :
  string ->
  Unix.open_flag list ->
  Unix.file_perm ->
  missing:(unit -> ('a, ([> Addon_records_errors.io_error ] as 'e)) result) ->
  (Unix.file_descr -> ('a, 'e) result) ->
  ('a, 'e) result
(** Opens the file close-on-exec, runs the function and closes the
    descriptor on every path, also when the function raises. An absent file
    gives [missing ()]. A [Unix.Unix_error] raised by the open or inside the
    function becomes an [`Io_error]; any other exception is raised again
    after the close. *)

val fsync_directory : fsync:(Unix.file_descr -> unit) -> string -> (unit, [> Addon_records_errors.io_error ]) result
(** Syncs a folder, so an entry created or renamed in it survives a crash. *)

val sync_folders : fsync:(Unix.file_descr -> unit) -> string list -> (unit, [> Addon_records_errors.io_error ]) result
(** Syncs each of these folders, in this order. *)

val sync_entry : fsync:(Unix.file_descr -> unit) -> string -> (unit, [> Addon_records_errors.io_error ]) result
(** Sync the directory holding an entry, then its own entry in the
    worker state folder. Visibility after a restart proves neither. *)

val make_directory : fsync:(Unix.file_descr -> unit) -> string -> (unit, [> Addon_records_errors.io_error ]) result
(** Creates the folder and any missing parents, syncing each parent that
    gained an entry, so a new folder survives a crash with its contents. A
    folder that exists is left as it is. *)

val read_at : Unix.file_descr -> int -> int -> string
(** At most [length] bytes from the offset as of [fstat], never more than the file holds
    past it, so a large [length] allocates only what is there. Raises
    [Unix.Unix_error]. *)

val write_all : Unix.file_descr -> string -> unit
(** Writes every byte, one [write] call after another, retrying a call a
    signal interrupted. Each call writes at most 64 KiB. Raises
    [Unix.Unix_error]; a call that writes nothing raises [EIO]. *)

val replace :
  fsync:(Unix.file_descr -> unit) -> temporary:string -> string -> string ->
  (unit, [> Addon_records_errors.io_error ]) result
(** [replace ~fsync ~temporary path text]: the file at [path] holds [text], or
    what it held before. The text is written to [temporary], a file in the same
    folder, synced and renamed, and then the folder is synced. After an error
    either of the two can be there after a crash. *)

val replace_checked :
  fsync:(Unix.file_descr -> unit) ->
  check:(unit -> (unit, ([> Addon_records_errors.io_error ] as 'e)) result) ->
  string -> string -> (unit, 'e) result
(** Stage in a fresh private file beside the destination. After syncing the
    bytes, run [check] immediately before rename. A refusal or write failure
    removes the staged file. An error syncing the directory after rename
    leaves the new file visible. *)

val publish_checked :
  Addon_records_writes.t option ->
  check:(unit -> (unit, ([> Addon_records_errors.io_error ] as 'e)) result) ->
  verify:(unit -> (unit, 'e) result) ->
  string -> string -> (unit, 'e) result
(** Stage and sync a private file before [check]. A refusal there cannot
    have replaced the destination. Observe the effect from immediately
    before rename through directory sync and [verify], so a failure after
    publication can never look like a refusal before the change. *)
