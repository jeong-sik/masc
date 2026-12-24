(** Resolve the explicit effort on a provider/model binding before the shared
    model default. A missing effort stays missing. Provider wire behavior
    (including a CLI's own defaults) is separate. *)
val declared :
  Runtime_schema.binding -> Runtime_schema.model_spec ->
  Llm_provider.Reasoning_effort.t option

val apply : Runtime_schema.binding -> Runtime_schema.model_spec -> Runtime_schema.model_spec
