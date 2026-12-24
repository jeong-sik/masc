(** Whether a turn on a Runtime may carry MASC's tools.

    An Agent Core Runtime answers from its resolved capability record: the
    AGENT_CORE catalog row when the catalog knows the model, otherwise the
    capabilities of the model's own table laid over the wire
    ({!Runtime_adapter.model_capabilities_override_of_model_spec}). The
    table's [tools-support] reaches that answer only for a model the catalog has
    no row for. An official client hands its tools to the model itself. *)
val declares_tools : Runtime_instance.t -> bool
