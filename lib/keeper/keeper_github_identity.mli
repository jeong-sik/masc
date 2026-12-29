(** Keeper-scoped GitHub CLI identity.

    GitHub CLI state is stored outside the generic Keeper secret projection.
    Token environment variables remain owned by [Keeper_secret_projection]. *)

type auth_result =
  { authenticated : bool
  ; login : string option
  ; scopes : string list option
      (** The OAuth scopes GitHub listed for the token in [X-OAuth-Scopes].
          [None] when it listed none, which is what a fine-grained PAT or an
          App token answers, and when the probe failed. *)
  ; error : string option
  }

type effective_probe_scope =
  [ `Host_process_credential_only
  | `Endpoint_process_only
  ]
(** Which machine's [gh] answered the [effective] probe.

    [`Host_process_credential_only]: the server ran the probe as its own
    process, with the Keeper's projected token environment. It reports this
    host and says nothing about what a container image or a guest holds.

    [`Endpoint_process_only]: the probe ran on the Keeper's remote endpoint
    through the exec lane. It reports that endpoint's [gh] and says nothing
    about this host. No token environment is projected onto an endpoint, so
    an observation carrying this scope has [stored] and [effective] equal and
    [projected_token_env_names] empty. *)

type observation =
  { keeper : string
  ; hostname : string
  ; config_dir : string
  ; projected_token_env_names : string list
  ; stored : auth_result
  ; effective : auth_result
  ; effective_probe_scope : effective_probe_scope
  ; checked_at_unix : float
  }

type login_scope =
  | Workflow
  | Write_packages
  | Read_packages
  | Project
  | Write_repo_hook
(** A scope a login may ask for beyond gh's own minimum ([repo], [read:org],
    [gist]). [Workflow] lets the token push changes under [.github/workflows];
    a workflow runs with the repository's secrets. [Write_packages] lets it
    publish to GitHub Packages, ghcr.io images among them, and includes
    [read:packages]; [Read_packages] is its download-only half. [Project] lets
    it read and change Projects (v2) the account can reach. [Write_repo_hook]
    lets it add and change repository webhooks, which post repository events
    to any URL. No login asks for any of them unless the operator chose it. *)

val login_scope_to_string : login_scope -> string
(** The name [gh auth login --scopes] and the login request body use. *)

val login_scope_of_string : string -> login_scope option
(** [None] for a name this module does not offer. *)

val all_login_scopes : login_scope list
(** Every scope an operator may choose, in the order a surface lists them. *)

val login_scopes_of_query : string option -> (login_scope list, string) result
(** The login request's [scopes] query value: comma-separated names. Absent or
    empty is no extra scope. A name not in {!all_login_scopes} is an [Error]
    naming it, so a surface that asked for a scope is told it was not given. *)

type login_lane =
  { run_login :
      scopes:login_scope list
      -> on_stdout_chunk:(string -> unit)
      -> on_stderr_chunk:(string -> unit)
      -> Unix.process_status * string * string
  ; run_login_with_token :
      token:string
      -> Unix.process_status * string * string
  ; secure_after_login : unit -> (unit, string) result
  ; observe_after_login : unit -> (observation, string) result
  }
(** Where one device-flow login runs, and where its result is then read.

    {!stream_login} owns the parts that do not vary — event framing, secret
    redaction, cancellation when the response closes, the timeout — and calls
    these three in order: [run_login], then on exit 0 [secure_after_login],
    then [observe_after_login]. [run_login] writes each output chunk as it
    arrives, which is what carries the one-time code to the operator before
    the process ends. A lane whose three functions reached different machines
    would report one machine's login as another's, so each lane keeps all
    three on the machine the login was written to. *)

val config_dir : config:Workspace.config -> keeper_name:string -> string
val is_config_file : keeper_dir:string -> path:string -> bool
(** An exact path owned by this Keeper's GitHub CLI or the derived Git
    credential configuration. No file is opened. *)

val container_config_dir : container_masc_dir:string -> keeper_name:string -> string

val git_config_global_env_name : string
(** ["GIT_CONFIG_GLOBAL"]: the environment variable pointing git at the
    derived credential-helper config inside a mounted GitHub CLI directory. *)

val git_credential_config_path : config_dir:string -> string
(** [<config_dir>/gitconfig]: the derived credential-helper config file
    inside [config_dir]. *)

val microvm_git_credential_env :
  config:Workspace.config ->
  keeper_name:string ->
  container_config_dir:string ->
  (string * string) list
(** [[git_config_global_env_name,
    git_credential_config_path ~config_dir:container_config_dir]] for a running
    microVM guest's mounted [container_config_dir] when the keeper is logged in
    to a GitHub host, and [[]] otherwise. A boot snapshot of such a keeper
    always holds that [gitconfig]. *)

val default_hostname : string
(** The GitHub host a login, a status read and a token read address when the
    caller names none. *)

val secret_files_of_base_path : base_path:string -> keeper_name:string -> string list
(** Paths of the GitHub CLI files that can hold credentials ([hosts.yml])
    for callers that hold only [base_path]. The directory is the one
    {!config_dir} names, which is where a login writes. Intended as
    [additional_secret_files] input for
    {!Keeper_secret_redaction.snapshot_with_additional_secret_files};
    missing files are ignored there, so the paths are safe to pass
    unconditionally. *)

val stored_token
  :  config:Workspace.config
  -> keeper_name:string
  -> hostname:string
  -> (string, string) result
(** The token this host's copy of the Keeper's gh CLI sends to [hostname],
    read from the hosts.yml under {!config_dir} at the moment of asking. gh
    keeps every account it was logged in as; this is the token of the account
    in use, and never that of another one.

    masc keeps no second copy: gh rewrites that file on login and logout, so
    a copy would answer with a credential the Keeper no longer has. This reads
    the host directory only; a caller that does not already know the Keeper's
    sandbox profile goes through {!Keeper_github_login_lane.credential},
    which answers a Remote_ssh Keeper with its endpoint instead.
    An absent or logged-out identity is an error naming what to do, not an
    empty string. *)
val ensure_config_dir : config:Workspace.config -> keeper_name:string -> (string, string) result
val overlay_config_env : config_dir:string -> string array -> string array
val projected_token_env_names : string array -> string list

type tool_identity_state =
  | Unconfigured
  | Configured of string

type captured_tool_identity
(** Immutable secret-bearing bytes and projections. Do not log or serialize
    this value. Publishable payload, revision and Docker snapshot derive from
    the same captured bytes and git configuration. *)

val capture_tool_identity :
  config:Workspace.config -> keeper_name:string ->
  (captured_tool_identity, string) result
(** Read the existing identity without creating a directory or copying files.
    Missing/unconfigured identities capture an empty payload. *)

val captured_tool_identity_of_files :
  (string * string) list -> (captured_tool_identity, string) result
(** Pure validation of an immutable snapshot's complete file set. Empty means
    Unconfigured. Reject duplicate/unknown files, absent hosts, malformed hosts,
    and missing or stale derived gitconfig; never print credential bytes. *)

val local_snapshot_of_capture :
  captured_tool_identity -> (string * (unit -> unit), string) result
(** Private directory for a guest boot. The caller retains the cleanup
    capability while any output can still need the captured secret files. *)

val captured_git_credential_env :
  captured_tool_identity -> config_dir:string -> (string * string) list

val captured_revision : captured_tool_identity -> string
val captured_payload : captured_tool_identity -> Fs_compat.directory_payload
val captured_environment :
  captured_tool_identity -> keeper_name:string -> container_config_dir:string ->
  (string * string) list
(** Derive credential wiring from these bytes rather than rereading live login
    state. Includes the Keeper's commit names and GH_CONFIG_DIR. *)

type docker_tool_projection =
  { args : string list
  ; environment : (string * string) list
      (** The same requested environment rendered in [args]; excludes mount
          syntax so typed guest plans need not reverse-parse CLI tokens. *)
  ; identity_state : tool_identity_state
  ; host_snapshot_dir : string
  ; revision : string
  ; cleanup : unit -> unit
  }

val current_tool_identity_revision :
  config:Workspace.config -> keeper_name:string -> (string, string) result
(** SHA-256 identity of the exact files a new tool snapshot would receive.
    The digest is comparison authority only and never exposes token bytes. *)

(** Stable-directory variant for keeper-lifetime containers: the mount is the
    live config directory (read-only), not a per-turn snapshot, so identity
    changes made on the host reach a running container through the bind
    mount. Includes the git credential wiring env; call
    [refresh_git_credential_config] on adoption to keep the derived gitconfig
    in step with hosts.yml. Always carries the Keeper's commit names
    ({!Exec_ssh_protocol.keeper_git_author_env}), also for an unconfigured
    Keeper, whose list holds only those. *)
val docker_args_persistent :
  config:Workspace.config ->
  keeper_name:string ->
  container_masc_dir:string ->
  (string list, string) result

(** Rewrites the derived gitconfig inside the stable config directory from
    the hosts it currently holds. Pure function of hosts.yml; a no-op when
    the keeper is unconfigured. A gitconfig that already holds that content
    with mode 0400 is left in place, so the mounted file keeps its inode
    across adoptions and token rotations. [Ok true] means the hosts give git
    a credential helper. *)
val refresh_git_credential_config :
  config:Workspace.config -> keeper_name:string -> (bool, string) result

(** The stable config directory of a keeper that is logged in: its hosts.yml
    gives gh a token for at least one host. [None] for any other keeper. An
    unsafe directory and a hosts.yml that cannot be read are errors. This
    creates nothing; [ensure_config_dir] does. *)
val existing_config_dir :
  config:Workspace.config -> keeper_name:string -> (string option, string) result

(** Per-dispatch identity for a Docker tool. Missing state and a safe
    directory whose [hosts.yml] gives gh no token are [Unconfigured]. Each
    dispatch receives an immutable read-only snapshot, including when the
    Keeper is unconfigured, plus an explicit cleanup capability. A host login
    that happens while a tool is running cannot change that tool's credential
    authority. Malformed state remains a typed error. The args always carry
    the Keeper's commit names ({!Exec_ssh_protocol.keeper_git_author_env}). *)
val docker_args_for_tool :
  config:Workspace.config ->
  keeper_name:string ->
  container_masc_dir:string ->
  (docker_tool_projection, string) result

val login_timeout_sec : float
(** Wall-clock ceiling for one device-flow login, in seconds. The browser half
    of the flow is a person's, so this bounds a person rather than a program. *)

val login_argv : hostname:string -> scopes:login_scope list -> string list
val login_with_token_argv : hostname:string -> string list
(** The [gh auth login --with-token] argv for authenticating via fine-grained PAT or personal access token. *)
(** The [gh auth login] argv every lane runs. It names no config directory:
    the lane places [GH_CONFIG_DIR] in the environment its own machine sees.
    It allocates no terminal and asks for none, so [gh] writes plain lines
    instead of rendering an interactive prompt. Measured 2026-09-03 with no
    terminal attached: [gh] writes nothing to stdout and puts the one-time code
    and the verification URL on stderr, then blocks until the browser half
    completes. A lane that delays a stderr chunk until the process exits
    therefore delivers the code only after the wait for it has expired.
    [scopes] become one [--scopes] argument; with none, [gh] asks for its own
    minimum and the argv is the one every login ran before scopes existed. *)

val auth_probe_argv : hostname:string -> string list
(** The argv whose stdout is the login name the identity resolves to on
    [hostname], and whose non-zero exit is the absence of one. *)

val auth_result_of_probe
  :  base_path:string
  -> keeper_name:string
  -> Unix.process_status * string * string
  -> auth_result
(** Read one {!auth_probe_argv} run as an [auth_result], redacting the
    Keeper's known secrets out of the failure detail first. Exposed so a lane
    that runs the probe somewhere other than this host reads its outcome by
    the same rule rather than by a second one. *)

val local_lane
  :  config:Workspace.config
  -> keeper_name:string
  -> hostname:string
  -> (login_lane, string) result
(** The lane for a Keeper whose GitHub directory is this host's: the login
    runs here against [<base>/.masc/keepers/<name>/github-cli], and both the
    permission fix-up and the observation read that same directory. Docker and
    Micro_vm mount that directory, so their logins belong here too. *)

val run_inherited : timeout_sec:float -> env:string array -> string list -> Unix.process_status
(** Run a subprocess with inherited stdio, bounded by [timeout_sec]. On
    timeout the child is SIGKILLed and reaped, and
    {!Process_eio.timed_out_status} is returned. *)

val observe :
  config:Workspace.config -> keeper_name:string -> hostname:string -> (observation, string) result
(** [effective] verifies projected credentials with the host process only.
    [effective_probe_scope] prevents callers from presenting it as proof that a
    Docker image contains a usable CLI/network stack. *)

val observation_to_yojson : observation -> Yojson.Safe.t

val confirms_host_token :
  config:Workspace.config -> keeper_name:string -> hostname:string ->
  login:string -> token:string -> bool
(** Verify the actual bearer selected for a host-side attachment against
    its declared GitHub host. The token stays out of argv and errors. *)

val stream_login :
  config:Workspace.config ->
  keeper_name:string ->
  scopes:login_scope list ->
  make_lane:(unit -> (login_lane, string) result) ->
  is_closed:(unit -> bool) ->
  send_event:(string -> Yojson.Safe.t -> unit) ->
  (unit, string) result
(** Run one device-flow login on the lane [make_lane] answers with, and report
    it as redacted streaming events: an [output] event per chunk, then either
    [complete] carrying the lane's verified observation or [error] carrying the failure.
    After the write, the stored and effective probes must both identify
    the same account. A failed check leaves the secured file in place.
    [make_lane] is called after the caller has opened its response, so a lane
    that reaches another machine to shape itself does not delay the reply, and
    a lane that cannot be shaped is reported as an [error] event. Closing the
    response cancels whichever stage is running -- [make_lane], the login
    process (its wait for a session slot included), or [observe_after_login]
    -- and reaps what that stage started. [secure_after_login] is the one
    stage a close does not stop, nor a cancel of the caller's fiber (an
    HTTP/2 stream reset): it runs only after the login process was seen to
    exit 0, when the credential is already written. A cancel that lands before
    that exit status reaches [stream_login] skips it. Output that arrives after
    the close is dropped. A close is seen through [is_closed], which
    is read while a stage runs, so a transport that learns of a closed client
    only from a failed write has to keep writing for a quiet login to see it.
    The login runs under {!login_timeout_sec},
    which on a lane whose machine caps concurrent sessions starts once a
    session slot is free: a login queued behind a busy endpoint waits for the
    slot first, and that wait carries no ceiling of its own. The caller must
    validate Keeper existence, and must pick the lane, before invoking it. *)

val device_login_notice : string
(** Shown before a device approval, on both the CLI and the HTTP stream. *)

val run_cli_login : lane:login_lane -> scopes:login_scope list -> int
(** Run one login on [lane], writing the child's stdout chunks to this
    process's stdout and its stderr chunks to this process's stderr as they
    arrive, then print the lane's observation as JSON. The one-time code is a
    stderr line, so it reaches the terminal through the second of those. Expects
    to run inside an [Eio_main.run] with [Process_eio] initialized: without one
    the host lane collects the child's output and replays it after exit, and the
    remote lane has no runtime to open a switch on. Answers 0 only when the
    login exited 0, its files were secured and the stored and effective
    identities authenticated as the same account. *)
val set_token :
  lane:login_lane ->
  token:string ->
  (observation, string) result
(** Set a personal access token for the Keeper on [lane]. Verify the same
    postcondition as {!run_cli_login}. The child's output may contain the
    submitted credential and is never included in a login failure. *)

val run_cli_set_token :
  lane:login_lane ->
  token:string ->
  int
(** Run token login on [lane] with [token] and print the resulting observation. *)

val run_cli_status : observe:(unit -> (observation, string) result) -> int
(** Print one observation, read by [observe] -- the Keeper's lane, so a
    Remote_ssh Keeper answers from its endpoint. Answers 0 only when it
    could be read. *)

val logout_version_argv : string list
val logout_argv :
  hostname:string -> user:string option -> version:string -> (string list, string) result
(** Remove only the saved login, without revoking a token at GitHub or
    asking Git's credential helpers to erase another user's login. [version]
    is the successful local [gh --version] output of the target machine.
    Only known local-only versions may omit [--no-revoke]. *)

val verify_logout :
  no_saved_login:(unit -> bool) ->
  (observation, string) result ->
  (observation, string) result
(** After a successful logout command, a failed probe can stand for an
    absent login only if the same machine confirms the saved login is
    gone. A projected credential still has to answer for itself. *)

val local_logout :
  config:Workspace.config -> keeper_name:string -> hostname:string ->
  user:string option -> (observation, string) result
(** Remove a login from an existing host directory and report the identities
    that remain. The CLI resolves the Keeper's machine before calling this. *)
