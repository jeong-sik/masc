(** What a store below [<base>/.masc] compares to know that an answer it kept
    still describes its files.

    The store keeps the answer with the stamps of the directories and files it
    was read from, and gives it again while every one of them has the same
    stamp. *)

type t
(** The full metadata of one path, as {!File_version_cache.Strict.version}. *)

val equal : t -> t -> bool

val of_stats : now:float -> owner_uid:int -> Unix.file_kind -> Unix.stats -> t option
(** The stamp of a path of this kind that [owner_uid] owns. [None] for another
    kind or owner, and while the path's times are not settled at [now]
    ({!Fs_compat.file_times_settled}). *)

val lstat : now:float -> owner_uid:int -> Unix.file_kind -> string -> t option
(** {!of_stats} of the path itself: a symbolic link is not followed. [None]
    also when the path is missing or cannot be examined. *)

type directories
(** The stamps of the three directories a store's files are reached through:
    the workspace, its [.masc] and the store's own. *)

val directories :
  now:float -> owner_uid:int -> base_path:string -> string -> directories option
(** [directories ~now ~owner_uid ~base_path dir] looks at [base_path], its
    [.masc] and the store's directory [dir]. [None] when one of them has no
    stamp, and for a [base_path] that is relative or ends in ["/"]. *)

val equal_directories : directories -> directories -> bool
