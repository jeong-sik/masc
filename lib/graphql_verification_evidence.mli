(** What a verification request submitted: the summary of requests, the evidence items, and the artifact checks. *)

val artifact_checks_result_typ :
  (Graphql_request_context.ctx, [ `ArtifactChecksResult ]) Gql_field_error.Schema.abstract_typ

val artifact_checks_as_listing :
  Published_artifact_check_store.listing ->
  (Graphql_request_context.ctx, [ `ArtifactChecksResult ]) Gql_field_error.Schema.abstract_value

val artifact_checks_as_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `ArtifactChecksResult ]) Gql_field_error.Schema.abstract_value

type verification_summary_snapshot = {
  vs_generated_at : string;
  vs_summary : Verification_summary.t;
  vs_fd_observation : Keeper_fd_pressure.observation;
}

val verification_summary_result_typ :
  (Graphql_request_context.ctx, [ `VerificationSummaryResult ]) Gql_field_error.Schema.abstract_typ

val verification_summary_as_snapshot :
  verification_summary_snapshot ->
  (Graphql_request_context.ctx, [ `VerificationSummaryResult ]) Gql_field_error.Schema.abstract_value

val verification_summary_as_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `VerificationSummaryResult ]) Gql_field_error.Schema.abstract_value

val verification_evidence_typ :
  (Graphql_request_context.ctx, Workspace_verification_operator_evidence.inspection option) Gql_field_error.Schema.typ
