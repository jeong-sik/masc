(** Where the requests of one turn start in the history, once a refusal has
    moved that start.

    A moved start is a position in the history, so it holds for every candidate
    the turn still calls. Kept by one candidate it would be lost at the next,
    which would then compose the whole history again. *)

type t

val create : Keeper_carried_front.seed_reader option -> t
(** Nothing has moved yet. Without a reader the turn has no stored start. *)

val stored : t -> Keeper_carried_front.seed_reader
(** The start the turn records keep. *)

val moved : t -> Keeper_carried_front.seed option
val move_to : t -> Keeper_carried_front.seed -> unit

val restore : t -> Keeper_carried_front.seed option -> unit
(** Puts back what {!moved} was. *)

val read : t -> Keeper_carried_front.seed_reader
(** The moved start in place of the stored one. The runtime's own stored
    refusal still stands beside it, because the moved start can lie exactly
    where that runtime refused. *)
