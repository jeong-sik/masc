(** Named models in the immutable installed catalog, before any account check. *)
type row =
  { id : string
  ; max_context : int
  ; accepted_efforts : string list option
  ; default_effort : Llm_provider.Reasoning_effort.t option
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_streaming : bool
  }

val matches_http : Runtime_schema.provider -> Agent_core.Provider_runtime_binding.t -> bool

val rows : ?defaults:Runtime_schema.config -> string -> (row list, string) result
(** Read one provider's scoped and permitted bare rows. Resolve capabilities
    from the same catalog. Only explicit, agreed and supported seed efforts
    are suggestions. No wire, credential or workspace reads. *)

val to_json : row -> Yojson.Safe.t
