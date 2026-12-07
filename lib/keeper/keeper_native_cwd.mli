(** The cwd an official client runs its native tools in for one Keeper.

    base_path is the operator's own checkout, so it is never the cwd (#39444).
    A Keeper whose sandbox mounts its host tree runs in that tree, under the
    base path. Every other Keeper runs outside the base path, so the base path
    is neither its cwd nor a folder above it and [<base_path>/.masc/auth] is
    not reached by walking up from the cwd (#39314). Its cwd is
    [<config_dir>/official-clients/<sha256 of the canonical base path>/<client folder>/<sha256 of the Keeper name>],
    a 0700 directory owned by the current user. *)

type client =
  | Codex_app_server  (** folder [codex-workspaces] *)
  | Acp  (** folder [acp-workspaces], shared by every ACP driver *)

val resolve
  :  config_dir:string option
  -> base_path:string
  -> keeper_name:string
  -> sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile option
  -> client
  -> (string, string) result
(** [config_dir] is the user's MASC config directory, as
    {!Env_config_core.masc_config_dir_opt} gives it; this module reads no
    environment. Resolves and creates the directory without following
    symbolic links or changing a path another user owns. [Error] is the
    reason it cannot be used, among them a Keeper with no host tree when
    [config_dir] is [None], relative, or inside the base path (a base path of
    [$HOME] holds [$HOME/.config/masc]). Nothing is created then. *)
