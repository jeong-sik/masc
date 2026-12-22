(** Short-lived observations of the files composing a Lane package or declaration. *)
type t

val directory : string -> t
(** Record the containing directory before reading a set of related files.
    A whole-directory replacement need not alter any member file. *)

val lstat_opt : string -> Unix.stats option
(** Only a path missing below an available parent is absent. A broken
    ancestor link raises [Unix.Unix_error] even if the leaf is missing. *)

val list_directory : string -> ((t * string list) option, string) result
(** List names through the observed directory handle. [Ok None] means
    the entry is absent. A broken link is an unavailable directory. *)

val read : ?resolved:string -> string -> t * string
(** Read and version the same regular-file descriptor. When a caller already
    resolved the name for package-relative lookup, track that resolution too.
    A missing file raises [Unix.Unix_error]. An interrupted read raises
    [End_of_file]. Non-regular inputs raise [Unix.Unix_error]. *)

val alias : path:string -> resolved:string -> t
(** Bind a workspace-checked path spelling to its approved physical file.
    Do not reopen the original name for contents. *)

type tree_error = Differs of string | Unreadable of string

val verify_tree : path:string -> (string * string) list -> (t list, tree_error) result
(** Compare an installed tree with the expected relative paths and contents
    under one open directory. No child may be a link or a special file.
    Returns the evidence for the caller to revalidate with {!current}. *)

val current : t list -> bool
(** Confirm all names and versions, including the parent identities and
    links shared by the opened files. Check both before returning the
    result of a complete read and before reusing it. *)

val composable : t list -> bool
(** Recheck cached inputs before combining them with a later observation.
    A new input may traverse a link in any of their parent directories,
    so each parent must still have the observed version. *)
