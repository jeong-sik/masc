(** Text of a Codex item that arrives in pieces, and whole when the item
    completes. *)

type t

val empty : t
val add : string -> t -> t

(** Text that is known whole. *)
val whole : string -> t

val contents : t -> string
val is_blank : t -> bool

(** What [whole] says beyond the pieces, or [None] when it does not begin with
    them. *)
val rest : t -> whole:string -> string option
