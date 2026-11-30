(** [masc runtime-model-list] and [masc runtime-model-info]: read the installed
    model catalog and print what it declares. Neither command asks an account
    which models it may use. *)

val runtime_model_list_cmd : int Cmdliner.Cmd.t
(** The [runtime-model-list] command: print one JSON object that lists the
    catalog's model IDs with their context limits and image-input support,
    for an official client ([claude-code] or [codex]) or, with [--provider],
    for one named catalog provider. Exits 1 with the message on stderr when both
    or neither are given, when the catalog cannot be loaded, or when the
    provider's rows cannot be read (an unknown provider among them). *)

val runtime_model_info_cmd : int Cmdliner.Cmd.t
(** The [runtime-model-info] command: print one JSON object with an exact
    model's declared context size from the installed catalog, optionally
    limited to a [--client] or a [--provider]. Exits 1 when the catalog cannot be
    loaded (message on stderr) or holds no single context size for the model
    (nothing printed). *)
