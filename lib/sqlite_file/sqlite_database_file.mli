(** File identity shared by SQLite writers and readers. Workspace links
    may change between calls. Never move a live SQLite database or any of
    its sidecars. Checking a pathname does not pin the underlying file. *)

type t

val inspect : follow:bool -> string -> (t option, string) result
(** [None] is an absent database. An unusable path returns [Error].
    [follow] controls whether the database itself may be a symbolic link. *)

val size : t -> int

val same : t -> t -> bool

val current : path:string -> t -> bool

val path_for_open : path:string -> t option -> (string, string) result
(** Resolve a workspace link before SQLite chooses the paths for its
    journal files. The parent must already exist. *)

val verify : path:string -> opened_as:string -> expected:t option -> (t, string) result
(** Check the selection again immediately after a cold open. *)
