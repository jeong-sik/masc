(** A checkout pinned before staging. All child processes receive argv,
    and raw Git records are consumed only after a complete capture. *)

type t

val pin : root:string -> (t, string) result
(** List tracked package paths from the index and their expected blobs
    from one commit. A checkout is required even for a preview. *)

val head : t -> string
val files : t -> string list
val radio_path : string -> string
val protocol : string
val scripts : string list
(** Repository paths of the entry point and source id helper. *)

val object_id : string -> bool
val short : string -> string
(** Display prefix of a validated Git object id. *)

val matches : t -> path:string -> string -> bool
(** Compare the raw bytes as a Git blob, independent of clean filters
    and edits to the working tree after the copy. *)

val membership_changes : t -> string list
(** Paths present in just one of the index and the committed package. *)

val record : t -> staging:string -> (string, string) result
(** Run a private copy of the pinned commit's source id helper for the
    same commit the package files came from. *)

val contains : root:string -> descendant:string -> commit:string -> (bool, string) result
val unchanged : t -> (unit, string) result
val admit : t -> upgrade:bool -> (unit, string) result
(** Verify HEAD and the requested relationship to origin/main. *)
