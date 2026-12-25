(** Runtime and provider accounts: credentials, usage windows, and standing. *)

type runtime_account_row =
  { ra_since : float
  ; ra_account : Runtime_accounts_view.account
  }

val usage_window_kind_typ :
  (Graphql_request_context.ctx, [ `UsageWindowKind ]) Gql_field_error.Schema.abstract_typ

val usage_window_kind_of :
  limit_id:string option ->
  Runtime_provider_usage_window.window_kind ->
  (Graphql_request_context.ctx, [ `UsageWindowKind ]) Gql_field_error.Schema.abstract_value

val runtime_account_typ :
  (Graphql_request_context.ctx, runtime_account_row option) Gql_field_error.Schema.typ

val provider_accounts_typ :
  (Graphql_request_context.ctx, Provider_accounts_view.t option) Gql_field_error.Schema.typ
