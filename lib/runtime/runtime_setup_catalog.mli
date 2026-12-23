(** What the setup inventory reads of a provider the catalog names. *)
val choice_of_catalog_kind : Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice
val supports_chat : Agent_core.Provider_runtime_binding.t -> bool
val accepts_api_key : Agent_core.Provider_runtime_binding.t -> bool
val matches_http : Runtime_schema.provider -> Agent_core.Provider_runtime_binding.t -> bool
