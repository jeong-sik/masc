(** [masc runtime-model-list] and [masc runtime-model-info]: read the installed
    model catalog and print what it declares. Neither command asks an account
    which models it may use. *)

val runtime_model_list_cmd : int Cmdliner.Cmd.t
(** The [runtime-model-list] command: print one JSON object that lists catalog
    model IDs with their context limits and image-input support, for an
    official client or, with [--provider], for one named catalog provider.
    [claude-code] and [codex] require one unambiguous catalog context per
    selection. Supported ACP drivers instead list the installed runtime.toml
    bindings with declared contexts, including distinct windows for a single
    wire model. [id] selects the binding and [api_name] is the wire name.
    Exits 1 with a message on stderr if both or neither are given, loading
    fails, the driver has no setup models or the provider is unknown. *)

val runtime_model_info_cmd : int Cmdliner.Cmd.t
(** The [runtime-model-info] command: print one JSON object with an exact
    model's declared context size from the installed catalog. [--client] and
    [--provider] narrow the rows, alone or together; a provider with no exact
    row of its own for the model also lets the rows without a provider name
    count. Exits 1 when the catalog cannot be loaded (message on stderr), or
    when the rows left hold no single context size for the model, an unknown
    [--provider] included (nothing printed). *)
