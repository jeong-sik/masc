(** Runtime and provider accounts: credentials, usage windows, and standing. *)

type runtime_account_row =
  { ra_since : float
  ; ra_account : Runtime_accounts_view.account
  }

val runtime_account_typ :
  (Graphql_request_context.ctx, runtime_account_row option) Gql_field_error.Schema.typ

val provider_accounts_typ :
  (Graphql_request_context.ctx, Provider_accounts_view.t option) Gql_field_error.Schema.typ
