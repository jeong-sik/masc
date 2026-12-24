(** Changes of the Keeper's metadata. *)

val apply :
  Keeper_owner_actor.t ->
  Keeper_owner_reducer.meta_command ->
  Keeper_input_birth.seed option ->
  answer:((Keeper_meta_contract.keeper_meta option, Keeper_owner_error.error) result -> unit) ->
  unit
(** With a seed, the first input of the new Keeper is registered in the operation
    store before its metadata is written. *)
