(** The snapshot behind [verificationRuns]. *)

val verification_runs_result_typ :
  (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Gql_field_error.Schema.abstract_typ

val verification_runs_as_snapshot :
  Graphql_verification_runs.verification_runs_snapshot ->
  (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Gql_field_error.Schema.abstract_value

val verification_runs_as_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Gql_field_error.Schema.abstract_value
