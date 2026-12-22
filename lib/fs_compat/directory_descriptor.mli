val open_root : string -> Unix.file_descr
val open_child : Unix.file_descr -> string -> Unix.file_descr
val open_entry : Unix.file_descr -> string -> Unix.file_descr
val names : Unix.file_descr -> string list
(** Low-level directory operations shared with the retained inventory and
    cleanup readers. Child operations accept one name. They never follow a
    final symbolic link. The caller must close the returned descriptor. *)

val with_regular_file :
  string -> (parents:(string * Unix.stats) list -> Unix.file_descr -> Unix.stats -> 'a) -> 'a
(** Walk an absolute, canonical file name from the filesystem root. Each
    component opens relative to its held parent. [parents] contains the
    descriptor observations for the directories traversed, outermost
    first. Use these identities to detect a shared ancestor that was
    replaced between reads. The descriptor expires with the callback.
    Blocking. Raises [Unix.Unix_error] on an unavailable path or a
    non-regular file, and [Invalid_argument] on a non-canonical path. *)
