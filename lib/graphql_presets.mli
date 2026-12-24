(** Saved presets: the list, and what one preset would set. *)

val presets_listing_typ :
  (Graphql_request_context.ctx, Prompt_preset.listing option) Gql_field_error.Schema.typ

val model_request_value_typ :
  (Graphql_request_context.ctx, (string * Runtime_schema.request_value) option) Gql_field_error.Schema.typ

val model_job_lack_typ :
  (Graphql_request_context.ctx, Models_view.job_lack option) Gql_field_error.Schema.typ

type preset_prompt_file_row =
  { ppf_key : string
  ; ppf_path : string option
  ; ppf_source : Prompt_registry_types.prompt_source
  }

type preset_detail_found =
  { pdf_snapshot : Prompt_preset.snapshot
  ; pdf_directory : string
  ; pdf_saved_settings : (bool, string) result
  ; pdf_jobs_back_to_default : Prompt_preset.back_to_default list option
  ; pdf_prompt_files : preset_prompt_file_row list
  ; pdf_default_prompts : Prompt_preset.default_comparison
  }

val preset_detail_result_typ :
  (Graphql_request_context.ctx, [ `PresetDetailResult ]) Gql_field_error.Schema.abstract_typ

val preset_detail_as_found :
  preset_detail_found ->
  (Graphql_request_context.ctx, [ `PresetDetailResult ]) Gql_field_error.Schema.abstract_value

val preset_detail_as_not_found :
  string ->
  (Graphql_request_context.ctx, [ `PresetDetailResult ]) Gql_field_error.Schema.abstract_value

val preset_detail_as_unavailable :
  string * string ->
  (Graphql_request_context.ctx, [ `PresetDetailResult ]) Gql_field_error.Schema.abstract_value
