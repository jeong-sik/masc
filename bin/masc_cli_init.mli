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

val init_cmd : base_path:string Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [init] command. [base_path] is the caller's term that resolves the
    workspace root and publishes it to in-process readers; the type alone does
    not say so. [main_eio] passes its own [base_path] term. *)

val skills_refresh_cmd : base_path:string Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [skills-refresh] command. *)
