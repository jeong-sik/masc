(** Identity of a selected tool metrics database, shared by the writer
    and readers. Workspace links may change between calls. Never move a
    live SQLite database or any of its sidecars. *)

type t

val inspect : string -> (t option, string) result
(** [None] is an absent database. An unusable path returns [Error]. *)

val same : t -> t -> bool

val current : path:string -> t -> bool

val path_for_open : path:string -> t option -> (string, string) result
(** Resolve a workspace link before SQLite chooses the paths for its
    journal files. The parent must already exist. *)

val verify : path:string -> opened_as:string -> expected:t option -> (t, string) result
(** Check the selection again immediately after a cold open. *)

val direct_stats : t -> Unix.stats option
(** Return stat information only if the database itself is not a link.
    Its sidecars must be inspected in the same directory. *)
