(** The prompt catalog and the captured prompt blocks. *)

type prompt_catalog = {
  pc_prompts : Prompt_registry.listed_prompt list;
  pc_held_back : (Prompt_override_persistence.entry * string) list;
}

val prompt_source_typ :
  (Graphql_request_context.ctx, Prompt_registry_types.prompt_source option) Gql_field_error.Schema.typ

val prompt_catalog_typ :
  (Graphql_request_context.ctx, prompt_catalog option) Gql_field_error.Schema.typ

val prompt_capture_index_typ :
  (Graphql_request_context.ctx, Keeper_prompt_capture.index_page option) Gql_field_error.Schema.typ
