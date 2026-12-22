(** Read the requested byte count from the current descriptor offset.
    Interrupted and partial reads resume at the first unwritten byte.
    Premature EOF returns [None]. Errors propagate to the caller, which
    owns the descriptor and decides what a short read means. *)
val read : Unix.file_descr -> length:int -> string option
