(** The host and sandbox read the same four fields for each commit of a file. *)

val valid_commit_hash : string -> bool
(** A lowercase object name that the diff route can accept. *)

val args : limit:int -> string list
(** Git log arguments before the pathspec. *)

val response : string list -> (Yojson.Safe.t, string) result
(** A successful empty history requires no rows. If any record is unreadable,
    the error identifies its position without repeating the commit data. *)
