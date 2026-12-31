(** What every seat besides the operator's is asked once a scene is told: which
    of its choices the character takes, and how.

    A seat has a number of its own at the table, and each number an output of
    its own in the package. So a cable leads each seat to whoever plays it, and
    the seats answer in any order. *)

val requests : system:string -> fits:(Yojson.Safe.t -> bool) -> Trpg_state.t -> Yojson.Safe.t list
(** For the seats that the round waits for, by their numbers. Nothing that
    another seat does meanwhile changes a request. The oldest rounds are left
    out until it fits, and what fits not even so is there as it is. *)

val seat_of : Trpg_state.t -> string -> string option
(** The seat that the request of this id waits for. *)

type does = { choice : int; how : string }  (** Counted from 1, as the scene lists its choices. *)

val written : Yojson.Safe.t -> (does, string) result
(** The answer, or what it is not. The scene may offer no such choice. *)
