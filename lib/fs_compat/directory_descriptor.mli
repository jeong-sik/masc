val open_root : string -> Unix.file_descr
val open_child : Unix.file_descr -> string -> Unix.file_descr
val open_entry : Unix.file_descr -> string -> Unix.file_descr
val names : Unix.file_descr -> string list
(** Low-level directory operations shared with the retained inventory and
    cleanup readers. Child operations accept one name. They never follow a
    final symbolic link. The caller must close the returned descriptor. *)

val volume_uuid : Unix.file_descr -> Uuidm.t option
(** The UUID stored on the volume that holds this open directory. Unlike
    [st_dev], which macOS assigns as it attaches disks, it names the same
    volume after a restart. [None] when the filesystem reports none, and
    always on Linux. Raises [Unix.Unix_error]. *)

val rename_noreplace :
  Unix.file_descr -> string -> Unix.file_descr -> string -> unit
(** Move one leaf between held directories only if the destination is
    absent. The platform operation performs the no-replace check. *)

val directory_chain : string -> (string * Unix.stats) list
(** Open every directory of an absolute canonical path, including the
    directory it names. Return the observations below the filesystem
    root in order. No component can be a link. *)

type alias = Link of { name : string; destination : string } | Same_entry

val read_alias : resolved:string -> string -> (string * Unix.stats) list * alias
(** Inspect a leaf through its held physical parent. The parent path must
    be absolute and canonical. Return the directories traversed, outermost
    first, and either the stored link name and raw destination, or
    [Same_entry] when both names identify the same non-link entry in
    this directory. [resolved] is the canonical name already obtained
    from [Unix.realpath]. A link replacing a directory, or a non-link
    different from [resolved], fails the walk. *)

val absent : string -> Unix.stats option
(** For an absolute canonical name, return the stat of its held parent if
    and only if the last component is absent. Links and special files are
    present. A missing ancestor or other failed check raises. *)

val with_regular_file :
  string -> (parents:(string * Unix.stats) list -> Unix.file_descr -> Unix.stats -> 'a) -> 'a
(** Walk an absolute, canonical file name from the filesystem root. Each
    component opens relative to its held parent. [parents] contains the
    descriptor observations for the directories traversed, outermost
    first. Use these identities to detect a shared ancestor that was
    replaced between reads. The descriptor expires with the callback.
    Blocking. Raises [Unix.Unix_error] on an unavailable path or a
    non-regular file, and [Invalid_argument] on a non-canonical path. *)
