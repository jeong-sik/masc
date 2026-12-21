(** The keeper tools whose declarations moved to
    [config/tools/masc_keeper_*.toml].

    Each value is decoded once at module initialization. A missing file or a
    declaration that does not decode refuses the boot rather than advertising a
    partial keeper surface, so a reader of these values never has to ask
    whether a schema loaded.

    [Keeper_schema.schemas] is the only consumer.
    [test_keeper_schema_toml_parity] pins the order it publishes them in. *)

val sandbox_start : Masc_domain.tool_schema
val sandbox_stop : Masc_domain.tool_schema
val status : Masc_domain.tool_schema
val audit : Masc_domain.tool_schema
val up : Masc_domain.tool_schema
val runtime_assign : Masc_domain.tool_schema
val delegate : Masc_domain.tool_schema
val delegate_status : Masc_domain.tool_schema
val delegate_cancel : Masc_domain.tool_schema
val delegate_list : Masc_domain.tool_schema
val delegate_status_many : Masc_domain.tool_schema
val delegate_targets : Masc_domain.tool_schema
val down : Masc_domain.tool_schema
val list : Masc_domain.tool_schema
val reset : Masc_domain.tool_schema
val msg : Masc_domain.tool_schema
val clear : Masc_domain.tool_schema
