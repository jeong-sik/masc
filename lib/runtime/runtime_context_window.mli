(** Bridge the typed runtime declarations and Agent Core observations to
    the extracted window decision. No lookups or credential reads. *)

val declared :
  binding:Runtime_schema.binding -> provider:Runtime_schema.provider ->
  model:Runtime_schema.model_spec -> (Runtime_context_laws.scope * int) option

val effective :
  (Runtime_context_laws.scope * int) option ->
  Llm_provider.Capabilities.capabilities option ->
  (int * Runtime_context_laws.source) option

val source_name : Runtime_context_laws.source -> string
