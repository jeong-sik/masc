(** [masc sandbox-image]: build a Keeper sandbox image from a recipe under a
    tag that names that one build, and record which build a catalog name
    starts from on this host. *)

val sandbox_image_ensure_exit :
  config_root:string -> Masc.Keeper_microvm_backend.t option -> int
(** What [masc setup] runs as its prepare-image step; returns an exit code.
    [config_root] is the configuration setup initialized and starts its
    server with; the catalog is read and written there, not where the
    terminal's [MASC_CONFIG_DIR] points. The other argument names the image
    store: [None] is Docker's, [Some backend] is that microVM runtime's. A
    runtime that builds no images (microsandbox) is
    an error before the catalog is read, whatever the catalog names. For the
    others: when the catalog has no [base] build for the store, a new tag is
    promoted, after building it unless the store already holds that tag. A
    promoted build the store still holds is left alone. One the catalog names
    and the store no longer has is an error and is not rebuilt. *)

val sandbox_image_cmd : base_path:string Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [sandbox-image] command with its [promote] subcommand. [base_path] is
    the caller's term that resolves the workspace root and publishes it to
    in-process readers; the type alone does not say so. [main_eio] passes its
    own [base_path] term. *)
