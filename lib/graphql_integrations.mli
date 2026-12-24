(** The integrations a runtime or a person can connect, and a person's own Keepers. *)

val person_integration_typ :
  (Graphql_request_context.ctx, Person_integrations_view.integration option) Gql_field_error.Schema.typ

val personal_keeper_typ :
  (Graphql_request_context.ctx, Personal_keepers_view.keeper option) Gql_field_error.Schema.typ

type setup_integration = {
  setup_integration_id : string;
  setup_runtime_ids : string list;
}

type setup_inventory_view = {
  setup_integrations : setup_integration list;
  setup_account_emails :
    Runtime_account_email.account Runtime_account_email.observation list;
}

val setup_inventory_typ :
  (Graphql_request_context.ctx, setup_inventory_view option) Gql_field_error.Schema.typ

val setup_inventory_of_config : Runtime_schema.config -> setup_inventory_view
