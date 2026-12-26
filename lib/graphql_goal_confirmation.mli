(** [Mutation.confirmGoal]: the operator's last word on a proven Goal.

    The input names the proof the operator read: the Goal, the criterion
    revision, the request and the verifier run. The Goal store refuses it when
    that is no longer the Goal's proof, so nothing else has to say that the
    screen was current. The answer is the Goal after the change. *)

type authorized =
  { config : Workspace.config
  ; operator_id : string  (** Who confirms. Never read from the input. *)
  }

val confirm :
  authorized ->
  goal_id:string ->
  criterion_revision:string ->
  request_id:string ->
  verification_run_id:string ->
  (Goal_store.goal, Goal_store.write_error) result
(** What the mutation does. The Candle step runs with it: a Goal whose payout
    cannot be recorded is not completed. *)

val make_fields :
  authorize:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  goal_typ:('ctx, Goal_store.goal option) Gql_field_error.Schema.typ ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [authorize] makes the check of one [Mutation] field. *)
