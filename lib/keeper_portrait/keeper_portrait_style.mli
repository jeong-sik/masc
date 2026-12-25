(** Art direction is independent of a Keeper's anatomy and wardrobe. *)
type t = Classic | Gothic | Gore

val all : t list
(** In declaration order, which {!of_name} draws from. *)

val to_string : t -> string
val of_string : string -> t option

val of_name : string -> t
(** Stable automatic style for a Keeper. This uses a separate seed from its
    body and starting equipment. A viewer may override it for a drawing. *)
