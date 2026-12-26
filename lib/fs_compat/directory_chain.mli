(** Making a directory with the directories above it. *)

val keep_removed : string -> unit
(** From now on {!make} does not make this directory in this process. When
    somebody removed it, what would have been written below it fails instead of
    putting an empty one back. The path is compared as it is written. *)

val make : perm:int -> string -> unit
(** @raise Unix.Unix_error when a directory is missing and not made, or the path
    is there and is not a directory. *)
