(** [masc sandbox-image]: build a Keeper sandbox image from a recipe under a
    tag that names that one build, and record which build a catalog name
    starts from on this host. *)

val sandbox_image_ensure_exit :
  base_path:string -> Masc.Keeper_microvm_backend.t option -> int
(** What [masc setup] runs as its prepare-image step; returns an exit code.
    The argument names the image store: [None] is Docker's, [Some backend] is
    that microVM runtime's. When the catalog has no [base] build for the
    store, it builds one under a new tag and promotes it. A promoted build the
    store still holds is left alone. One the catalog names and the store no
    longer has is an error and is not rebuilt. *)

val sandbox_image_cmd : base_path:string Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [sandbox-image] command with its [promote] subcommand. [base_path] is
    the caller's term that resolves the workspace root and publishes it to
    in-process readers; the type alone does not say so. [main_eio] passes its
    own [base_path] term. *)
