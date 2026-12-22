(** Short-lived observations of the files composing a Lane package or declaration. *)
type t

val directory : string -> t
(** Record the containing directory before reading a set of related files.
    A whole-directory replacement need not alter any member file. *)

val read : ?resolved:string -> string -> t * string
(** Read and version the same regular-file descriptor. When a caller already
    resolved the name for package-relative lookup, track that resolution too.
    A missing file raises [Unix.Unix_error]. An interrupted read raises
    [End_of_file]. Non-regular inputs raise [Unix.Unix_error]. *)

val alias : path:string -> resolved:string -> t
(** Bind a workspace-checked path spelling to its approved physical file.
    Do not reopen the original name for contents. *)

val same_tree : t list -> bool
(** All shared parent names referred to the same directories when opening
    the files, even if their names moved back before the final check. *)

val current : t -> bool
(** The name still resolves to the observed version. Use this at the end
    of the entire load, including its dependent reads, and on reuse. *)
