(** Named models in a single catalog snapshot, before any account check. *)
type row =
  { id : string
  ; max_context : int
  ; accepted_efforts : string list option
  ; default_effort : Llm_provider.Reasoning_effort.t option
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_image_output : bool
  ; supports_streaming : bool
  ; thinking_control_format : Llm_provider.Capabilities.thinking_control_format
  }

val choice_of_catalog_kind : Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice
val supports_chat : Agent_core.Provider_runtime_binding.t -> bool
val accepts_api_key : Agent_core.Provider_runtime_binding.t -> bool
val matches_http : Runtime_schema.provider -> Agent_core.Provider_runtime_binding.t -> bool

val rows :
  ?defaults:Runtime_schema.config -> ?declarations:Llm_provider.Catalog_snapshot.t ->
  string -> (row list, string) result
(** Read one provider's scoped and permitted bare rows. Resolve capabilities
    from the same catalog. Only explicit, agreed and supported seed efforts
    are suggestions. Omitting [declarations] selects the installed snapshot.
    This query does not probe accounts or load a workspace. *)

val rows_for : Agent_core.Provider_runtime_binding.t -> (row list, string) result
(** Use the provider and model policy the server admitted together.
    A missing model catalog cannot fall back to the installed one. *)

val to_json : row -> Yojson.Safe.t
