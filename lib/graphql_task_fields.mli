(** GraphQL types for the parts of a Task: lifecycle, contract, rejections, flaws, and handoff. *)

type task_claimed_view = {
  tc_assignee : string;
  tc_claimed_at : string;
}

type task_in_progress_view = {
  tip_assignee : string;
  tip_started_at : string;
}

type task_awaiting_verification_view = {
  tav_assignee : string;
  tav_started_at : string;
  tav_submitted_at : string;
  tav_verification_id : string;
}

type task_done_view = {
  td_assignee : string;
  td_completed_at : string;
  td_notes : string option;
}

type task_cancelled_view = {
  tcan_cancelled_by : string;
  tcan_cancelled_at : string;
  tcan_reason : string option;
}

val task_lifecycle_typ :
  (Graphql_request_context.ctx, [ `TaskLifecycle ]) Gql_field_error.Schema.abstract_typ

val lifecycle_as_todo :
  unit ->
  (Graphql_request_context.ctx, [ `TaskLifecycle ]) Gql_field_error.Schema.abstract_value

val lifecycle_as_cancelled :
  task_cancelled_view ->
  (Graphql_request_context.ctx, [ `TaskLifecycle ]) Gql_field_error.Schema.abstract_value

val task_contract_typ :
  (Graphql_request_context.ctx, Masc_domain.task_contract option) Gql_field_error.Schema.typ

val task_key_codec : (string * string) Graphql_relay_connection.key_codec

val task_connection_key : Masc_domain.task -> string * string

val task_unanswered_rejection_typ :
  (Graphql_request_context.ctx, Workspace.unanswered_rejection option) Gql_field_error.Schema.typ

val task_flaw_rejection_typ :
  (Graphql_request_context.ctx, Masc_domain.Flaw_rejection.t option) Gql_field_error.Schema.typ

val task_handoff_typ :
  (Graphql_request_context.ctx, [ `TaskHandoff ]) Gql_field_error.Schema.abstract_typ

val wrap_task_handoff :
  Masc_domain.stored_handoff_context ->
  (Graphql_request_context.ctx, [ `TaskHandoff ]) Gql_field_error.Schema.abstract_value
