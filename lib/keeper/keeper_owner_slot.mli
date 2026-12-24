(** Who takes the Keeper's one turn slot, and the child that runs the turn.

    The rules of the slot are in {!Keeper_turn_slot.turn_in_flight}. *)

val start_next_turn : Keeper_owner_actor.t -> unit
(** Give a free slot to the line whose turn it is. A parked autonomous turn that
    can no longer start is answered first. *)

val may_claim : Keeper_owner_actor.t -> Keeper_interrupt_token.t option -> bool
(** Whether this caller may take the next queued operation: the running chat
    child, before its first claim, or a caller without a child on a free slot. *)

val offer_autonomous :
  Keeper_owner_actor.t ->
  offer:int ->
  run:(unit -> 'a) ->
  resolve:('a Keeper_turn_slot.autonomous_response, Keeper_owner_error.error) result Eio.Promise.u ->
  unit

val withdraw_autonomous : Keeper_owner_actor.t -> int -> unit

val run_maintenance_if_idle :
  Keeper_owner_actor.t ->
  defer_to_chat:bool ->
  run:(unit -> 'a) ->
  resolve:('a Keeper_turn_slot.autonomous_response, Keeper_owner_error.error) result Eio.Promise.u ->
  unit
