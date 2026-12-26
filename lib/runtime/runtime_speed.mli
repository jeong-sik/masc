(** How fast a step asks to be answered. A step that says nothing is answered at
    the ordinary speed of its service, and asks for nothing. A faster answer uses
    more of the account's plan. *)

type t =
  | Fast
  | Ultrafast
[@@deriving show, eq, enumerate]

val to_string : t -> string
(** The word a step writes. *)

val of_string : string -> t option

val not_above : t -> t list
(** The speed and the slower ones, fastest first. *)
