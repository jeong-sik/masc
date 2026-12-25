(** The cwd an official client runs its native tools in for one Keeper, and
    the HOME a Codex Keeper starts with.

    base_path is the operator's own checkout, so it is never the cwd (#39444).
    A Keeper whose sandbox mounts its host tree runs in that tree, under the
    base path. Every other Keeper runs outside the base path, so the base path
    is neither its cwd nor a folder above it and [<base_path>/.masc/auth] is
    not reached by walking up from the cwd (#39314). Its cwd is
    [<config_dir>/official-clients/<sha256 of the canonical base path>/<client folder>/<sha256 of the Keeper name>],
    a 0700 directory owned by the current user. *)

type client =
  | Codex_app_server  (** folder [codex-workspaces] *)
  | Claude_code  (** folder [claude-workspaces] *)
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

val codex_home
  :  config_dir:string option
  -> base_path:string
  -> keeper_name:string
  -> (string, string) result
(** The HOME a Codex Keeper's app-server starts with:
    [<config_dir>/official-clients/<sha256 of the canonical base path>/codex-homes/<sha256 of the Keeper name>],
    made as {!resolve} makes a private cwd and refused for the same reasons,
    whatever the Keeper's sandbox. Codex reads [$HOME/.agents/skills] as a
    user skill root, so with the server's HOME a Keeper got the skills the
    operator installed for their own use (#55195). MASC writes nothing in
    it. The login is not here: the account home stays the client's
    [CODEX_HOME]. *)

val muse_home
  :  config_dir:string option
  -> base_path:string
  -> keeper_name:string
  -> (string, string) result
(** The HOME a Muse Code Keeper's host starts with:
    [<config_dir>/official-clients/<sha256 of the canonical base path>/muse-homes/<sha256 of the Keeper name>],
    made as {!resolve} makes a private cwd and refused for the same reasons,
    whatever the Keeper's sandbox. With the server's HOME the host loaded the
    operator's muse settings, plugins, skills and rules (#54680). It is kept
    across starts, so a session the Keeper resumes is where the next host looks
    for it; the saved sessions no binding names go before a new pooled host
    starts ({!Runtime_muse_home.remove_unnamed_sessions}).
    The host's start places the links to the operator's sign-in in it
    ({!Runtime_muse_home.prepare}). *)

val antigravity_dir
  :  config_dir:string option
  -> base_path:string
  -> keeper_name:string
  -> (string, string) result
(** The [--gemini-dir] an Antigravity Keeper's hosts start with:
    [<config_dir>/official-clients/<sha256 of the canonical base path>/antigravity-dirs/<sha256 of the Keeper name>],
    made as {!resolve} makes a private cwd and refused for the same reasons,
    whatever the Keeper's sandbox. agy finds a conversation only in the folder
    it was started with, so the Keeper's hosts share one
    ({!Runtime_antigravity_kept_dir}). *)

val muse_empty_workspace
  :  temp_dir:string
  -> base_path:string
  -> keeper_name:string
  -> (string, string) result
(** The cwd of a Muse Code Keeper's host with no native tools: the folder
    [masc-muse-workspace-<sha256 of the canonical base path>-<sha256 of the Keeper name>]
    in [temp_dir], made when missing. Its path is the same at every start
    with the same [temp_dir], since muse refuses to resume a session whose
    first cwd is gone. MASC
    writes nothing in it and the host has no tool that writes, so it stays
    empty; nothing in MASC removes it. [Error], naming the path, when it is a
    symbolic link, is not a folder or belongs to another user. *)

val base_folder
  :  config_dir:string option
  -> canonical_base:string
  -> (string option, string) result
(** [<config_dir>/official-clients/<sha256 of canonical_base>]: the folder
    that holds every private folder {!resolve}, {!codex_home}, {!muse_home}
    and {!antigravity_dir} make for that base path, whatever the Keeper. It does not
    hold the host tree {!resolve} makes under the base path for a Keeper
    whose sandbox mounts one. [canonical_base] is the [Unix.realpath] of an
    existing base path. [Ok None] when those folders are never made in
    [config_dir]: it is [None] or lies inside the base path. [Error] names a
    relative [config_dir]. Creates, checks and removes nothing. *)

val private_folders
  :  config_dir:string option
  -> canonical_base:string
  -> keeper_name:string
  -> (string list, string) result
(** Every folder of that Keeper in {!base_folder}, made or not: the private
    cwd {!resolve} gives each client, {!codex_home}, {!muse_home} and
    {!antigravity_dir}. [Ok []] when {!base_folder} gives [None], and [Error]
    as it does. Creates, checks and removes nothing. *)

val antigravity_dirs_made
  :  config_dir:string option
  -> canonical_base:string
  -> (string list, string) result
(** Every folder {!antigravity_dir} has made for that base path. [Error] when
    they cannot be listed, and as for {!base_folder}. *)
