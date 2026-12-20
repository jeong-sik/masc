(** Blocking writes to a newly created regular file with a single writer,
    no append flag and no buffered channel writes. The caller owns the
    descriptor and closes it on success or failure. *)

val write_prefix : Unix.file_descr -> length:int -> bytes -> unit
(** Write the first [length] bytes completely, checking the soft file-size
    limit before each system call. A failed write can leave a partial file.
    @raise Unix.Unix_error on failure, including [EFBIG] for the inherited
    file-size limit. *)

val write_string : Unix.file_descr -> string -> unit
(** Same contract for a complete string. *)
