(** Tiny verifier input tree shared by file, event and query tests. *)
val files : string list
val registry : string
val digest : string
val entry : (string * Yojson.Safe.t) list
val receipt : (string * Yojson.Safe.t) list
val report : string

val create : root:string -> unit
(** Populate the two input trees of an empty directory. Leave both
    publications (registry and report) to the caller. *)
