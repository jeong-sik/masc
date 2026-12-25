(** [masc init] and [masc skills-refresh]: seed a workspace's config root from
    the assets embedded in this binary, and reconcile the builtin Skill
    packages with the ones it ships. *)

val init_for_setup : base_path:string -> record_default:bool -> int
(** What [masc setup] runs as its initialize step: [masc init] over the whole
    config root, without [--force], and returns its exit code. It leaves the
    routine per-file and per-Skill lines out and still prints the closing
    count line, failures and the Skills kept for operator review.
    [record_default] also records [base_path] as the default workspace for
    later commands when nothing failed. *)

val init_cmd : int Cmdliner.Cmd.t
(** The [init] command. It makes the workspace folder, so it takes
    {!Masc_cli_workspace.base_path_or_new}. *)

val skills_refresh_cmd : int Cmdliner.Cmd.t
(** The [skills-refresh] command. *)
