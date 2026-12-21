(** Whole-file advisory locks tied to an open file description.
    The range always starts at zero and includes future growth. An unrelated
    open and close of the inode cannot release the holder's lock. *)

type mode = Shared | Exclusive

val lock : Unix.file_descr -> mode -> unit
(** Wait until acquired. This blocks a system thread. Do not run it on a
    scheduler thread. Closing the final copy of the descriptor releases it. *)

val try_lock : Unix.file_descr -> mode -> bool
(** [false] means the request conflicted. Other failures raise [Unix.Unix_error]. *)

val unlock : Unix.file_descr -> unit
(** Unlock explicitly, including when another copy of this descriptor exists. *)
