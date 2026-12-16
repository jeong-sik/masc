(** Config directory resolution — SSOT for locating MASC config files.

    Resolution order: [MASC_CONFIG_DIR] env > [<workspace>/.masc/config] for
    the adopted workspace ({!Adopted_workspace}), else the recorded default >
    missing. Checked-in repo [config/] may be reported as a bootstrap seed, but
    it is never an active config-root fallback.

    The module caches the result of the first [resolve] call. Adopting another
    workspace starts a new reading; use [reset] to force re-evaluation after
    env var changes (e.g. [MASC_CONFIG_DIR] in tests). *)

(** {1 Types} *)

type source =
  | Env
  | Local_masc
  | Invalid_env
  | Missing

type status =
  | Ready
  | Warn
  | Invalid_env_status
  | Missing_status

type path_item = {
  path : string;
  exists : bool;
  source : source;
}

type resolution = {
  status : status;
  warnings : string list;
  config_root : path_item;
  prompts : path_item;
  keepers : path_item;
}

type inputs = {
  cwd : string;
  executable_name : string;
  base_path : string option;
  env_config_dir : string option;
}

(** {1 SSOT filenames}

    Documented in [docs/TOML-RELOAD-MATRIX.md]. *)
val runtime_toml_filename : string

val candle_toml_filename : string

val inputs_from_env : unit -> inputs
(** Snapshot current environment (cwd, executable, env vars). *)

val current_working_dir : unit -> string
(** Current working directory, falling back to an absolute host root when the
    process cwd has been deleted. Returns the pinned server directory in O(1)
    without a [getcwd] syscall when {!pin_working_dir} has been called. *)

val pin_working_dir : string -> unit
(** Pin the process working directory after server startup [chdir] so hot
    request-path callers avoid repeated [getcwd(3)] syscalls. {!reset} keeps
    the pin; an empty [path] clears it. *)

val base_path_or_cwd : unit -> string
(** The adopted workspace, else the recorded default ({!Host_config.host}), or
    {!current_working_dir} when neither gives one. *)

val initial_env_home : string option
(** Process-start [HOME] snapshot after shared env trimming. [None] when unset
    or empty. Use this when path policy must not observe in-process HOME
    mutation. *)

val resolve : unit -> resolution
(** Cached resolution. First call evaluates, subsequent calls return the cache. *)

val resolve_with : inputs -> resolution
(** Uncached resolution from explicit inputs. *)

val reset : unit -> unit
(** Clear the cached resolution. A read already in progress must observe the
    new generation before it can publish its result. The {!pin_working_dir}
    pin stays. *)

module For_testing : sig
  val resolve_from : (unit -> inputs) -> resolution
  (** Use the same cache as {!resolve}, with a caller-supplied input reader so
      a test can reset the cache while a cold read is in progress. *)
end

(** {1 Path accessors}

    Convenience functions that call [resolve ()] internally. *)

val prompts_dir : unit -> string
val keepers_dir : unit -> string

val tools_dir : unit -> string
(** [<config-root>/tools] — runtime home of the managed tool definition
    assets ([Managed_asset_sync.Tools]). Created on demand by the asset
    sync; a fresh config root does not have it yet. *)

val mcp_dir : unit -> string
(** [<config-root>/mcp] — runtime home of the managed MCP surface assets
    ([Managed_asset_sync.Mcp]). Created on demand by the asset sync, like
    {!tools_dir}, and deliberately absent from the diagnostics record for the
    same reason. *)

val identity_dir : unit -> string
(** [<config-root>/identity] — runtime home of the managed Keeper OAuth
    provider declarations ([Managed_asset_sync.Identity]). Created on demand by
    the asset sync and kept out of the boot-warning diagnostics record. *)

val identity_overrides_dir : unit -> string
(** [<config-root>/identity-overrides] — operator-owned Keeper OAuth provider
    declaration overrides under the resolved config root. *)

val identity_client_setup_dir : unit -> string
(** [<config-root>/identity-client-setup] — runtime home of the managed shared
    OAuth client setup guides ([Managed_asset_sync.Identity_client_setup]). *)

val base_path_config_root : cwd:string -> string -> string
(** [base_path_config_root ~cwd base_path] returns
    [<base_path>/.masc/config] after applying the same base-path normalization
    used by resolver internals. This helper does not honor
    [MASC_CONFIG_DIR]; callers that need env override semantics should use
    {!resolve_for_base_path}. *)

val environment_for_workspace :
  cwd:string -> base_path:string -> env:string array -> string array
(** Environment for a child operating on a workspace whose own configuration
    was selected by the caller. Replaces inherited [MASC_CONFIG_DIR] with the
    workspace's config root, retaining all other entries without changing the
    parent environment. The environment names no workspace: the caller gives
    the child [--base-path]. This is an explicit child-launch boundary, not a
    change to resolver precedence: use it after selecting or validating the
    local configuration. *)

val resolve_for_base_path : base_path:string -> resolution
(** Resolve the config root for an explicit workspace [base_path]. Explicit
    [MASC_CONFIG_DIR] overrides are still honored, but
    the adopted workspace and process cwd do not replace the caller's
    workspace. A relative override is anchored to that workspace, matching
    global resolution of an adopted workspace. *)

val config_root_path_for_base_path : base_path:string -> string
(** [config_root_path_for_base_path ~base_path] is the path of
    [(resolve_for_base_path ~base_path).config_root] without its existence
    checks: [MASC_CONFIG_DIR] when set, otherwise {!base_path_config_root}.
    A server of [base_path] reads its configuration there. *)

val keepers_dir_in_config_root : config_root:string -> string
(** [keepers_dir_in_config_root ~config_root] is the Keeper declaration
    directory under a config root the caller already chose. Setup chooses the
    workspace's own root ({!base_path_config_root}) because it starts its
    server with that root ({!environment_for_workspace}). *)

val keepers_dir_for_base_path : base_path:string -> string
(** [keepers_dir_for_base_path ~base_path] returns the keepers directory for an
    explicit workspace base path. [MASC_CONFIG_DIR] moves it, as it moves the
    rest of the config root. *)

val prompts_dir_for_base_path : base_path:string -> string
(** [prompts_dir_for_base_path ~base_path] returns the prompt markdown
    directory for an explicit workspace base path. Unlike {!prompts_dir} it
    does not consult the process cwd or the adopted workspace, so a server
    given its base path gets that workspace's prompts and a test can name the
    workspace it is measuring. *)

val runtime_toml_path_for_base_path : base_path:string -> string
(** Canonical [runtime.toml] path for an explicit workspace, honoring the same
    config-root override and base-path rules as {!resolve_for_base_path}. The
    file need not exist. *)

val candle_toml_path_for_base_path : base_path:string -> string
(** Canonical [candle.toml] path for an explicit workspace, under the same
    config root as {!runtime_toml_path_for_base_path}. The file need not exist:
    no file means the Candle reward currency is off. *)

val keeper_toml_path_in_config_root : config_root:string -> string -> string
(** [keeper_toml_path_in_config_root ~config_root name] is [keepers/<name>.toml]
    under {!keepers_dir_in_config_root}, whether or not the file exists. *)

val keeper_toml_path_for_base_path : base_path:string -> string -> string
(** [keeper_toml_path_for_base_path ~base_path name] is [keepers/<name>.toml]
    under the base path's keepers directory whether or not the file exists:
    the one spelling of where a declaration is expected, so a not-found error
    can name the path the loader looked at. *)

val keeper_toml_path_opt_for_base_path :
  base_path:string -> string -> string option
(** [keeper_toml_path_opt_for_base_path ~base_path name] is
    {!keeper_toml_path_for_base_path} when that file exists. *)

(** {1 .masc/ root sub-directory accessors}

    All non-config artifacts under [<base>/.masc/<sub>/] route through these
    helpers instead of hand-built base_path plus .masc child string-literals
    direct construction. The path layout itself remains the single SSOT for
    where each subsystem keeps state, but the layout decision lives in one
    place (this module) rather than scattered across callers.

    Each takes the caller's already-resolved [base_path] (the result of
    server bootstrap resolution) and returns the canonical child path.
    No filesystem access; directory creation is the caller's responsibility. *)

val masc_root : base_path:string -> string
(** [<base_path>/.masc/]. Equivalent to [Common.masc_dir_from_base_path] but
    re-exported here so callers depend on the resolver SSOT, not on
    [Common]. *)

val auth_dir : base_path:string -> string
(** [<base_path>/.masc/auth/]. Internal keeper token storage. *)

val credentials_dir : base_path:string -> string
(** [<base_path>/.masc/credentials/]. Per-credential file storage. *)

val repos_dir : base_path:string -> string
(** [<base_path>/.masc/repos/]. Managed repository checkouts. *)

val repos_relative_path : id:string -> string
(** [".masc/repos/<id>"], relative to the base path.

    [Repo_manager_types.repository.local_path] is stored relative and resolved
    by [Repo_store.local_path], which concats it onto the base path. A caller
    that needs that default must not use {!repos_dir}: the result would be
    resolved twice. Before this existed the HTTP repository constructor built
    the literal inline. *)

val tmp_dir : base_path:string -> string
(** [<base_path>/.masc/tmp/]. Short-lived process artifacts. *)

val locks_dir : base_path:string -> string
(** [<base_path>/.masc/locks/]. Process and build lock files. *)

val packages_dir : base_path:string -> string
(** [<base_path>/.masc/packages/]. Installed Lane Add-on package folders: the
    browser package [masc browser-lane-setup] writes and the Exact worker
    packages this server carries. *)

val constitution_dir : base_path:string -> string
(** [<base_path>/.masc/constitution/]. Ledger of the articles this world's
    keepers ratified for themselves. One world's norms never reach
    another, so the path is base-path scoped like every other state directory
    here. *)

val microvm_shim_dir : base_path:string -> string
(** [<base_path>/.masc/microvm/shim/]. The static [masc-exec-shim] the
    operator installs for microVM guests; mounted read-only into every guest. *)

val microvm_shim_config_dir : base_path:string -> string
(** [<base_path>/.masc/microvm/shim-config/]. One directory per image name,
    holding the guest shim config the runtime writes for that image; a guest
    mounts only its own image's. *)

val microvm_identity_dir : base_path:string -> backend:string -> string
(** [<base_path>/.masc/microvm/identity/<backend>/]. The caller supplies the
    canonical backend spelling; this leaf resolver does not select a runtime. *)

val microvm_agent_socket_dir : base_path:string -> string
(** [<base_path>/.masc/microvm/agent/]. The host ends of the sockets Apple
    [container] publishes for guest agents. A process that can connect to one
    can have that guest's agent run a request as its keeper, so the directory
    is the server's alone. *)

val wiki_dir : base_path:string -> string
(** [<base_path>/.masc/wiki/]. The wiki's pages with its [index.md] and
    [log.md]. *)

val event_queue_bulk_backups_dir : base_path:string -> string
(** [<base_path>/.masc/event-queue-bulk-backups/]. One backup file per
    bulk event-queue operation, written before the rows change. *)

(** {2 Config-rooted file accessors} *)

(** ["repositories.toml"]. SSOT basename of the repository catalog file, so
    callers that surface *which* config file gated a decision (e.g. the
    playground repo [policy_source] field) label it from one constant instead
    of a scattered literal. [repositories_toml_path] derives from this. *)

val repositories_toml_path : base_path:string -> string
(** [<base_path>/.masc/config/repositories.toml]. Direct derivation from
    [base_path]. *)

(** {1 Env introspection}

    Sanitized env var readers that strip inherited test values when running
    under a test executable. Config paths honour
    [MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE], which decides where settings are
    read from rather than where state is written. *)

(** [absolute_path path] returns [path] as an absolute path, resolving
    relative [path] against the process cwd via [current_working_dir]. Prefer
    [absolute_path_from ~cwd] when the caller has an explicit anchor so the
    anchor stays the SSOT. *)
val absolute_path : string -> string

type canonical_base_path_error =
  | Empty_after_normalization
  | Could_not_derive_absolute of { input : string }

val canonical_base_path_error_to_string : canonical_base_path_error -> string

val canonical_base_path : string -> (string, canonical_base_path_error) result
(** Canonical identity for a MASC workspace base path. Applies
    {!Env_config_core.normalize_masc_base_path_input}, anchors relative inputs
    at {!current_working_dir}, then normalizes once more. Thus [base_path] and
    [base_path/.masc] resolve to the same absolute identity. Invalid input is a
    typed error; callers must not fall back to the raw string. *)

val current_env_config_dir_opt : unit -> string option

(** Sanitize inherited test environment values.
    Strips env vars captured at process start when running under a test
    executable without [MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE]. *)
val sanitize_inherited_test_env_opt :
  running_under_test_executable:bool ->
  allow_inherited:bool ->
  initial:string option ->
  current:string option ->
  string option

(** {1 Warnings and logging} *)

val warnings : unit -> string list
val log_warnings : ?context:string -> unit -> unit
(** Emit warnings via [Log.warn] if any. Idempotent per signature. *)

val log_resolution : ?context:string -> unit -> unit
(** Emit a single info line with the resolved config root source and path.
    Notes [MASC_CONFIG_DIR] shadowing of local_masc overlays. *)

(** {1 Serialization} *)

val source_to_string : source -> string
val status_to_string : status -> string
val to_json : resolution -> Yojson.Safe.t

val config_dirname : string
(** The config directory {!base_path_config_root} names below [<base>/.masc]. *)

val credentials_dirname : string
(** The directory {!credentials_dir} names below [<base>/.masc]. *)

val tmp_dirname : string
(** The directory {!tmp_dir} names below [<base>/.masc]. *)

val locks_dirname : string
(** The directory {!locks_dir} names below [<base>/.masc]. *)

val packages_dirname : string
(** The directory {!packages_dir} names below [<base>/.masc]. *)

val constitution_dirname : string
(** The directory {!constitution_dir} names below [<base>/.masc]. *)

val wiki_dirname : string
(** The directory {!wiki_dir} names below [<base>/.masc]. *)

val runtime_dirname : string
(** The runtime directory below [<base>/.masc]. *)

val microvm_dirname : string
(** The directory the microvm paths sit in below [<base>/.masc]. *)

val repos_dirname : string
(** The repository mirror directory below [<base>/.masc]. *)

val keeper_toml_suffix : string
(** What {!keeper_toml_filename} appends to a Keeper name. *)
