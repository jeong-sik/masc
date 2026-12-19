(** Blocking file operations the log and the kept bodies share. A worker is
    single-domain, so these run on its one thread. Every [Unix] failure
    comes back as an [`Io_error] that names the operation and the path. *)

val io : string -> string -> Unix.error -> [> Addon_records_errors.io_error ]
(** [io operation path error] *)

val fsync_directory : string -> (unit, [> Addon_records_errors.io_error ]) result
(** Syncs a folder, so an entry created or renamed in it survives a crash. *)

val make_directory : string -> (unit, [> Addon_records_errors.io_error ]) result
(** Creates the folder and any missing parents, syncing each parent that
    gained an entry, so a new folder survives a crash with its contents. A
    folder that exists is left as it is. *)

val read_from : Unix.file_descr -> int -> string
(** The bytes from the offset to the end. Raises [Unix.Unix_error]. *)

val read_at : Unix.file_descr -> int -> int -> string
(** At most [length] bytes from the offset, fewer at the end of the file.
    Raises [Unix.Unix_error]. *)

val close : Unix.file_descr -> unit
(** Closes, ignoring a failure: the bytes were already synced or only read. *)
