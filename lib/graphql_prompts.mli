(** The prompt catalog and the captured prompt blocks. *)

val prompt_item_typ :
  (Graphql_request_context.ctx, Prompt_registry.listed_prompt option) Gql_field_error.Schema.typ

val prompt_override_typ :
  (Graphql_request_context.ctx, Prompt_registry.saved_override option) Gql_field_error.Schema.typ

val prompt_catalog_typ :
  (Graphql_request_context.ctx, Prompt_registry.catalog option) Gql_field_error.Schema.typ

val prompt_capture_index_typ :
  (Graphql_request_context.ctx, Keeper_prompt_capture.index_page option) Gql_field_error.Schema.typ
