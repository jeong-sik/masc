(** Bindings for one generation of Rocq source observation. *)

type t

val scan : unit -> (t, Unix.error) result
val equal : t -> t -> bool
val targets : t -> Native_file_change.target list
(** One native target per inode. All logical paths retain directory guards. *)

val drift : t -> Native_file_change.target list -> (bool, Unix.error) result
(** Check only affected directory guards and immediate input rosters.
    File contents have their own native notifications. *)
