(** A vote and a reaction refer to the same typed Board target. On disk
    the key is the exact target kind, identifier and voter joined by colons.
    The voter's namespace separator is part of its identifier. *)
open Board_types

type t = reaction_target * Agent_id.t

val post : post_id:Post_id.t -> voter:Agent_id.t -> t
val comment : comment_id:Comment_id.t -> voter:Agent_id.t -> t
val of_string : string -> t option
val to_string : t -> string
val target : t -> reaction_target
val voter : t -> Agent_id.t
