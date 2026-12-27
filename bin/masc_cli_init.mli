(** [masc init] and [masc skills-refresh]: seed a workspace's config root from
    the assets embedded in this binary, reconcile the builtin Skill packages
    with the ones it ships, and write the Add-on packages it carries. *)

val init_for_setup : base_path:string -> record_default:bool -> int
(** What [masc setup] runs as its initialize step: [masc init] over the whole
    config root, without [--force], and returns its exit code. It leaves the
    routine lines per file, Skill and Add-on package out and still prints the
    closing count line, failures and the Skills kept for operator review. An
    Add-on package that is not written is named and does not change the code.
    [record_default] also records [base_path] as the default workspace for
    later commands when nothing failed. *)

val init_cmd : int Cmdliner.Cmd.t
(** The [init] command. It makes the workspace folder, so it takes
    {!Masc_cli_workspace.base_path_or_new}. *)

val skills_refresh_cmd : int Cmdliner.Cmd.t
(** The [skills-refresh] command. *)
