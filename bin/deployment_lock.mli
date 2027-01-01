(** Interoperable exclusive installation lock on an open directory.
    Closing the last descriptor for this open file releases the lock. *)
val lock_directory : Unix.file_descr -> unit
