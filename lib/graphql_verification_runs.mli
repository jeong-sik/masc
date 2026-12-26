(** GraphQL types for the parts of a verification run, of a Task and of a Goal: tools, stages, outcomes, and state. *)

type goal_verification_review_kind =
  | Gvrk_proof
[@@deriving enumerate]

val goal_verification_review_kind_of :
  Goal_verification_run_registry.review_kind -> goal_verification_review_kind

type verification_run_unavailable_reason = Vru_absent [@@deriving enumerate]

val verification_run_result_typ :
  (Graphql_request_context.ctx, [ `VerificationRunResult ]) Gql_field_error.Schema.abstract_typ

val verification_run_unavailable_as_result :
  verification_run_unavailable_reason ->
  (Graphql_request_context.ctx, [ `VerificationRunResult ]) Gql_field_error.Schema.abstract_value

val goal_verification_review_run_result_typ :
  (Graphql_request_context.ctx, [ `GoalVerificationReviewRunResult ]) Gql_field_error.Schema.abstract_typ

val goal_verification_review_run_unavailable_as_result :
  verification_run_unavailable_reason ->
  (Graphql_request_context.ctx, [ `GoalVerificationReviewRunResult ]) Gql_field_error.Schema.abstract_value

type verification_tool_call
(** A tool call of the verifier, as one caller reads it. *)

val tool_calls :
  words_readable:bool ->
  Verification_run_registry.tool_observation list ->
  verification_tool_call list
(** What a call asked and what the tool answered quote the files the verifier
    read. [words_readable] says whether the caller may read those files.
    Without it both answer null; the tool's name, its disposition and its
    times stay. *)

type verification_run_completed_view = {
  vr_outcome : Verification_run_registry.outcome;
  vr_evaluator_runtime : string option;
  vr_elapsed_seconds : float;
  vr_tools : verification_tool_call list;
}

type verification_runs_snapshot = {
  vr_generated_at : string;
  vr_runs : Verification_run_registry.run list;
}

val verification_run_state_typ :
  (Graphql_request_context.ctx, [ `VerificationRunState ]) Gql_field_error.Schema.abstract_typ

val vr_state_as_completed :
  verification_run_completed_view ->
  (Graphql_request_context.ctx, [ `VerificationRunState ]) Gql_field_error.Schema.abstract_value

val vr_state_as_running :
  unit ->
  (Graphql_request_context.ctx, [ `VerificationRunState ]) Gql_field_error.Schema.abstract_value

type goal_verification_run_completed_view = {
  gvr_outcome : Goal_verification_run_registry.outcome;
  gvr_evaluated_verdict : Goal_verification_run_registry.evaluated_verdict option;
  gvr_evaluator_runtime : string option;
  gvr_elapsed_seconds : float;
  gvr_tools : verification_tool_call list;
}

val goal_verification_review_kind_typ :
  (Graphql_request_context.ctx, goal_verification_review_kind option) Gql_field_error.Schema.typ

val goal_verification_run_state_typ :
  (Graphql_request_context.ctx, [ `GoalVerificationRunState ]) Gql_field_error.Schema.abstract_typ

val gvr_state_as_completed :
  goal_verification_run_completed_view ->
  (Graphql_request_context.ctx, [ `GoalVerificationRunState ]) Gql_field_error.Schema.abstract_value

val gvr_state_as_running :
  unit ->
  (Graphql_request_context.ctx, [ `GoalVerificationRunState ]) Gql_field_error.Schema.abstract_value

val goal_verification_review_run_key_codec : (float * string) Graphql_relay_connection.key_codec

val goal_verification_review_run_key : Goal_verification_run_registry.run -> float * string

val goal_review_runs :
  Graphql_request_context.live_ctx -> goal_id:string -> Goal_verification_run_registry.run list

val goal_verification_review_run_total_count_doc : string
