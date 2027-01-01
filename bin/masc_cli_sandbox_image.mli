(** [masc sandbox-image]: build a Keeper sandbox image from a recipe under a
    tag that names that one build, and record which build a catalog name
    starts from on this host. *)

val sandbox_image_ensure_exit :
  config_root:string ->
  settings:(unit -> (unit, string) result) ->
  Masc.Keeper_microvm_backend.t option ->
  int
(** What [masc setup] runs as its prepare-image step; returns an exit code.
    [config_root] is the configuration setup initialized and starts its
    server with; the catalog is read and written there. [settings] applies the
    runtime.toml of that workspace; only a build that uses it asks. The last
    argument names the image store: [None] is Docker's, [Some backend] is that
    microVM runtime's. A microsandbox selection is an error before the catalog
    is read.
    Firecracker checks that the promoted kernel and root filesystem are
    present in the local store. For recipe stores with no [base] build a new tag is
    promoted, after building it unless the store already holds that tag. A
    promoted build the store still holds is left alone. One the catalog names
    and the store no longer has is an error and is not rebuilt. *)

val sandbox_image_cmd : int Cmdliner.Cmd.t
(** The [sandbox-image] command with its [promote] subcommand. [base_path] is
    the caller's term that resolves the workspace root and publishes it to
    in-process readers; the type alone does not say so. [main_eio] passes its
    own [base_path] term. *)
