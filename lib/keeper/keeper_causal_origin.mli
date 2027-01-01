(** Resolve a Keeper turn's closed {!Causal_origin.t} from typed turn inputs.

    Pure classification over {!Keeper_turn_opening.t},
    {!Keeper_turn_principal.turn_speaker}, and
    {!Keeper_approval_origin.admission}. No prompt text or raw log string is
    parsed. *)

val of_turn :
  ?origin_turn_ref:Ids.Turn_ref.t ->
  ?verification_origin:(string -> Ids.Turn_ref.t option) ->
  opening:Keeper_turn_opening.t ->
  speaker:Keeper_turn_principal.turn_speaker ->
  approval_admission:Keeper_approval_origin.admission ->
  unit ->
  Causal_origin.t
(** Compute the turn's closed causal origin.

    - [origin_turn_ref] is the upstream {!Ids.Turn_ref.t} propagated from a
      parent Keeper's delegated chat operation, if present.
    - [verification_origin] looks up the submitting turn's {!Ids.Turn_ref.t}
      for a [Task_outcome] or [Completion_authority_rejected] wake given its
      verification id. *)
