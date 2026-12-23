(** Named models in a single catalog snapshot, before any account check. *)
type row =
  { id : string
  ; max_context : int option  (** [None]: the catalog does not say. *)
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_image_output : bool
  ; supports_streaming : bool
  }

val choice_of_catalog_kind : Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice
val supports_chat : Agent_core.Provider_runtime_binding.t -> bool
val accepts_api_key : Agent_core.Provider_runtime_binding.t -> bool
val matches_http : Runtime_schema.provider -> Agent_core.Provider_runtime_binding.t -> bool

val rows :
  declarations:Llm_provider.Catalog_snapshot.t -> string -> (row list, string) result
(** Read one provider's scoped and permitted bare rows. Resolve capabilities
    from the same catalog. A model made only for speech, transcription, images
    or video takes no turn and is left out. This query does not probe accounts
    or load a workspace. *)

val rows_for : Agent_core.Provider_runtime_binding.t -> (row list, string) result
(** Use the provider and model policy the server admitted together.
    A missing model catalog cannot fall back to the installed one. *)
