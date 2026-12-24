(** How long Tasks take from claim to accepted work over a window. *)

type task_loop_window =
  | Tlw_day
  | Tlw_week
  | Tlw_month
[@@deriving enumerate]

val task_loop_window_arg_typ : task_loop_window option Gql_field_error.Schema.Arg.arg_typ

val task_loop_result_typ :
  (Graphql_request_context.ctx, [ `TaskLoopResult ]) Gql_field_error.Schema.abstract_typ

val load_task_loop_result :
  Workspace_utils.config -> task_loop_window ->
  (Graphql_request_context.ctx, [ `TaskLoopResult ]) Gql_field_error.Schema.abstract_value
