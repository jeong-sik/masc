(** The shutdown reservation, and stopping the Owner. *)

module Shutdown_id = Keeper_shutdown_types.Operation_id

val begin_ :
  Keeper_owner_actor.t -> Shutdown_id.t ->
  answer:((Keeper_turn_slot.begin_shutdown_result, Keeper_owner_error.error) result -> unit) -> unit

val rollback :
  Keeper_owner_actor.t -> Shutdown_id.t ->
  answer:((Keeper_turn_slot.rollback_shutdown_result, Keeper_owner_error.error) result -> unit) -> unit

val restore :
  Keeper_owner_actor.t -> Shutdown_id.t ->
  answer:((Keeper_turn_slot.restore_shutdown_result, Keeper_owner_error.error) result -> unit) -> unit

val transition :
  Keeper_owner_actor.t ->
  from_operation_id:Shutdown_id.t ->
  to_operation_id:Shutdown_id.t option ->
  answer:((Keeper_turn_slot.transition_shutdown_result, Keeper_owner_error.error) result -> unit) ->
  unit

val await_idle :
  Keeper_owner_actor.t -> resolve:(unit, Keeper_owner_error.error) result Eio.Promise.u -> unit
(** Answers once no turn runs. *)

val begin_stopping :
  Keeper_owner_actor.t -> resolve:(unit, Keeper_owner_error.error) result Eio.Promise.u -> unit
(** Refuse new work and stop the running turn. Answers when that turn has been
    settled. *)
