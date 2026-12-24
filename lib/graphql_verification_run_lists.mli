(** The snapshots behind [verificationRuns] and [goalVerificationRuns]. *)

type goal_verification_runs_snapshot = {
  gvr_generated_at : string;
  gvr_rows : Goal_verification_run_registry.row list;
}

val verification_runs_result_typ :
  (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Gql_field_error.Schema.abstract_typ

val verification_runs_as_snapshot :
  Graphql_verification_runs.verification_runs_snapshot ->
  (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Gql_field_error.Schema.abstract_value

val verification_runs_as_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Gql_field_error.Schema.abstract_value

val goal_verification_runs_snapshot_typ :
  (Graphql_request_context.ctx, goal_verification_runs_snapshot option) Gql_field_error.Schema.typ
