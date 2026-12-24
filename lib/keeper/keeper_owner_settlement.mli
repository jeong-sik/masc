(** What the end of a child leaves in the operation store. *)

val finish_child :
  Keeper_owner_actor.t ->
  Keeper_owner_command.child_completion ->
  answer:((unit, Keeper_owner_error.error) result -> unit) ->
  unit
(** Settle the operation the child claimed, run the cancels that waited for the
    child, release the slot, then answer the child and whoever waited for it. *)
