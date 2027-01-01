(** GraphQL types for the parts of a Goal: phase, measure, criterion review, proof, activity, and measurement. *)

type unavailable_reason_kind =
  | Ur_missing_after_init
  | Ur_unreadable
  | Ur_nonregular
  | Ur_not_json
  | Ur_schema_rejected
[@@deriving enumerate]

val unavailable_reason_kind_of : Goal_store.reason -> unavailable_reason_kind

type mirror_status_kind =
  | Ms_absent
  | Ms_unreadable
  | Ms_nonregular
  | Ms_decodes
  | Ms_rejected
[@@deriving enumerate]

val mirror_status_kind_of : Goal_store.mirror_status -> mirror_status_kind

type reset_step_kind =
  | Rs_repair_field
  | Rs_reset_goal_store
  | Rs_restore_permission
  | Rs_inspect_path
[@@deriving enumerate]

val reset_step_kind_of : Goal_store.reset_step -> reset_step_kind

type authority_kind =
  | Ak_system_llm_agent
  | Ak_human_operator
[@@deriving enumerate]

val authority_kind_of_stored_string : string -> (authority_kind, Gql_field_error.t) result

val goal_phase_kind_arg_typ : Goal_phase.Kind.t option Gql_field_error.Schema.Arg.arg_typ

val goal_phase_typ :
  (Graphql_request_context.ctx, Goal_phase.t option) Gql_field_error.Schema.typ

val goal_measure_typ :
  (Graphql_request_context.ctx, [ `GoalMeasure ]) Gql_field_error.Schema.abstract_typ

val wrap_goal_measure :
  Goal_measure.t ->
  (Graphql_request_context.ctx, [ `GoalMeasure ]) Gql_field_error.Schema.abstract_value

val goal_criterion_typ :
  (Graphql_request_context.ctx, Goal_store.criterion option) Gql_field_error.Schema.typ

val goal_criterion_review_typ :
  (Graphql_request_context.ctx, [ `GoalCriterionReview ]) Gql_field_error.Schema.abstract_typ

val criterion_review_as_goal_criterion_review :
  Graphql_goal_ledgers.criterion_review_view ->
  (Graphql_request_context.ctx, [ `GoalCriterionReview ]) Gql_field_error.Schema.abstract_value

val completion_authority_kind_typ :
  (Graphql_request_context.ctx, authority_kind option) Gql_field_error.Schema.typ

val goal_confirmation_timing_typ :
  (Graphql_request_context.ctx, [ `GoalConfirmationTiming ]) Gql_field_error.Schema.abstract_typ

val timing_as_goal_confirmation_timing :
  Graphql_goal_ledgers.confirmation_timing_view ->
  (Graphql_request_context.ctx, [ `GoalConfirmationTiming ]) Gql_field_error.Schema.abstract_value

val goal_historical_completion_typ :
  (Graphql_request_context.ctx, [ `GoalHistoricalCompletion ]) Gql_field_error.Schema.abstract_typ

val hist_as_pending :
  Graphql_goal_ledgers.proof_pending_view ->
  (Graphql_request_context.ctx, [ `GoalHistoricalCompletion ]) Gql_field_error.Schema.abstract_value

val goal_completion_state_typ :
  (Graphql_request_context.ctx, [ `GoalCompletionState ]) Gql_field_error.Schema.abstract_typ

val comp_as_idle :
  unit ->
  (Graphql_request_context.ctx, [ `GoalCompletionState ]) Gql_field_error.Schema.abstract_value

val comp_as_pending :
  Graphql_goal_ledgers.proof_pending_view ->
  (Graphql_request_context.ctx, [ `GoalCompletionState ]) Gql_field_error.Schema.abstract_value

val goal_verification_ledger_error_typ :
  (Graphql_request_context.ctx, string option) Gql_field_error.Schema.typ

val goal_verification_result_typ :
  (Graphql_request_context.ctx, [ `GoalVerificationResult ]) Gql_field_error.Schema.abstract_typ

val goal_linked_task_summary_typ :
  (Graphql_request_context.ctx, [ `GoalLinkedTaskSummary ]) Gql_field_error.Schema.abstract_typ

val linked_tasks_as_counted :
  keeper_names:string list option ->
  Graphql_goal_ledgers.goal_linked_task_summary_view ->
  (Graphql_request_context.ctx, [ `GoalLinkedTaskSummary ]) Gql_field_error.Schema.abstract_value

val linked_tasks_as_uncounted :
  string ->
  (Graphql_request_context.ctx, [ `GoalLinkedTaskSummary ]) Gql_field_error.Schema.abstract_value

val goal_activity_typ :
  (Graphql_request_context.ctx, [ `GoalActivity ]) Gql_field_error.Schema.abstract_typ

val activity_as_observed :
  Graphql_goal_activity.goal_activity_observed_view ->
  (Graphql_request_context.ctx, [ `GoalActivity ]) Gql_field_error.Schema.abstract_value

val activity_as_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `GoalActivity ]) Gql_field_error.Schema.abstract_value

val goal_measurement_typ :
  (Graphql_request_context.ctx, [ `GoalMeasurement ]) Gql_field_error.Schema.abstract_typ

val goal_measurement_of :
  (Goal_measurement.t list, string) result -> Goal_store.goal ->
  (Graphql_request_context.ctx, [ `GoalMeasurement ]) Gql_field_error.Schema.abstract_value

val goal_unavailable_reason_kind_typ :
  (Graphql_request_context.ctx, unavailable_reason_kind option) Gql_field_error.Schema.typ

val goal_mirror_status_kind_typ :
  (Graphql_request_context.ctx, mirror_status_kind option) Gql_field_error.Schema.typ

val goal_reset_step_kind_typ :
  (Graphql_request_context.ctx, reset_step_kind option) Gql_field_error.Schema.typ
