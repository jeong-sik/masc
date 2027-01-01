(** File attribution from one full [git blame --porcelain] read. *)

val args : string list
val index_args : string list
(** Used after a failed blame to distinguish an untracked file. *)

val response : file_path:string -> string list -> (Yojson.Safe.t, string) result
(** Adjacent lines from one commit share a span. Local changes have no
    author or commit timestamp. An incomplete group refuses the answer. *)
