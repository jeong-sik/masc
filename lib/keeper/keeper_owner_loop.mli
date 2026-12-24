(** The Owner's drain: one fiber takes one command after another, so everything
    in {!Keeper_owner_actor} has a single writer. *)

val run : Keeper_owner_actor.t -> unit
(** Runs until a failed restart settlement or a cancellation ends it. Callers
    that still wait then hear [Owner_closed]. *)
