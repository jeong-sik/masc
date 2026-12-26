(** Authorization decisions made on one snapshot. Both paths use the same
    recorded grants, permission set and revocations. *)

val for_keeper :
  Authz_state.t -> keeper:Authz_keeper_state.keeper -> now:float ->
  Authz_decision.facts

(** A person asks a model on a Runtime they own, on the direct channel.
    No delegation, Keeper policy, host account or tool-use grant is implied.
    The caller has already authenticated the person and checked read access
    for every resource made available to the model. *)
val own_model :
  Authz_zone.trusted ->
  owner:Authz_types.User_id.t ->
  pat:Authz_types.Pat_binding.t ->
  runtime_id:Authz_types.Runtime_id.t ->
  now:float ->
  (Authz_types.Provider_account_id.t, Authz_decision.deny_reason) result
