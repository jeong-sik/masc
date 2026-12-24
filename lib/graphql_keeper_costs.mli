(** What Keepers cost: the month's efficiency, the cost window, and gateway spend. *)

val keeper_efficiency_month_typ :
  (Graphql_request_context.ctx, Keeper_efficiency.month_view option) Gql_field_error.Schema.typ

val keeper_cost_window_typ :
  (Graphql_request_context.ctx, Keeper_cost_view.t option) Gql_field_error.Schema.typ

val ledger_read_result : (unit -> ('a, string) result) -> ('a, Gql_field_error.t) result

val keeper_gateway_spend_window_typ :
  (Graphql_request_context.ctx, Keeper_efficiency.Gateway_spend.window option) Gql_field_error.Schema.typ
