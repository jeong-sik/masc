(** Blocking writes to a regular file with a single writer and no buffered
    channel writes. Except for {!append_string}, writes use a descriptor
    without [O_APPEND]. The caller owns the
    descriptor and closes it on success or failure. *)

val write_prefix : Unix.file_descr -> length:int -> bytes -> unit
(** Write the first [length] bytes completely, checking the soft file-size
    limit before each system call. A failed write can leave a partial file.
    @raise Unix.Unix_error on failure, including [EFBIG] for the inherited
    file-size limit. *)

val write_string : Unix.file_descr -> string -> unit
(** Same contract for a complete string. *)

val check_extent : position:int64 -> length:int -> unit
(** Check the proposed extent against the process' soft file-size limit
    before truncating or appending. Raises [Unix_error EFBIG] on overflow. *)

val append_string : Unix.file_descr -> string -> unit
(** Append to a regular file opened with [O_APPEND]. Check the current end
    of file before every write, since the descriptor offset does not
    determine the write position. As for {!write_string}, concurrent
    changes to file size or the process limit are outside the guarantee. *)
