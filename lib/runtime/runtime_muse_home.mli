(** The [HOME] a Muse Code host starts with, and the three names in it that
    lead back to the operator's sign-in.

    muse 1.4.25 reads the operator's configuration through [HOME] and a few
    variables: its settings folder [$XDG_CONFIG_HOME/muse] (else
    [~/.config/muse]) with [settings.json] (hooks, permission profile, MCP
    servers) and [AGENTS.md], its data folder (installed plugins, skills,
    sessions), the personal skill folders [~/.agents/skills],
    [~/.claude/skills] and [$CODEX_HOME/skills], and the rules
    [~/.claude/CLAUDE.md] and [$CODEX_HOME/AGENTS.md]. A host started with the
    server's [HOME] loaded all of them (#54680). So the host gets a [HOME] of
    its own, and the variables of {!variables_left_out} are removed from its
    environment.

    The sign-in is the one thing the two homes share. [auth.json] in the
    settings folder names the account and where its token is kept; on macOS
    the token is a login-keychain item, and macOS finds the login keychain
    only at [$HOME/Library/Keychains/login.keychain-db]: with another [HOME]
    the item was not found (security(1), 2026-12-08). muse takes a lock on
    [.auth.json.lock] beside [auth.json] and writes [auth.json] as a new file
    (the operator's file had its birth time equal to its change time after
    a token refresh, while the lock file kept its first birth time). {!prepare}
    links all three names to the operator's files, so every host refreshes the
    token under the operator's one lock.

    The host's own [settings.json] holds one setting, the permission profile
    of runtime.toml's [official_clients.muse_permission_profile]
    ({!settings}). *)

val operator_settings_folder : env:string array -> (string, string) result
(** The folder that holds the operator's [auth.json]: [$XDG_CONFIG_HOME/muse]
    when [XDG_CONFIG_HOME] is an absolute path, else [$HOME/.config/muse].
    [Error] when neither variable is an absolute path. Reads no file. *)

type sign_in
(** Where the operator's sign-in lives, read from the server's environment. *)

val operator_sign_in : env:string array -> (sign_in, string) result
(** {!operator_settings_folder}, and the operator's login keychain:
    [$HOME/Library/Keychains/login.keychain-db] when that is a file; otherwise
    the host gets no keychain link. *)

val links : sign_in -> (string * string) list
(** Each link {!prepare} places, as (path under the host's [HOME], target):
    [.config/muse/auth.json] and [.config/muse/.auth.json.lock] to the files
    of the same names in the operator's settings folder, and
    [Library/Keychains/login.keychain-db] to the operator's login keychain
    when they have one. *)

val settings : permission_profile:string -> string
(** The text of the host's [.config/muse/settings.json]:
    [permissions.default_profile] set to [permission_profile], with the
    format's [schema_version] at the top and in [permissions]. No other
    setting. *)

val prepare : home:string -> sign_in -> (unit, string) result
(** Place {!links} under [home], an existing folder, and write {!settings}
    with the configured profile
    ([Env_config_runtime.Official_clients.muse_permission_profile]) at
    [.config/muse/settings.json]. Missing folders on the way are made
    [0700]. A name that already links to its target is kept; any other file
    or link there is replaced by the link in one rename, since muse writes
    [auth.json] as a new file. A [settings.json] with the same text is kept;
    any other is replaced in one rename by a new [0600] file. [Error] when
    the profile cannot be read, a folder on the way is not a folder, or a
    name is a folder; nothing else in [home] is touched. *)

val share_unpacked : home:string -> config_dir:string -> (unit, string) result
(** Keep a host whose [HOME] is made for one start from unpacking what muse
    carries in its own binary once more. When they are missing, muse writes
    its bundled skills into [.local/share/muse/skills/bundled] and its bundled
    plugins into [.local/share/muse/plugins/cache/builtin]. Both names become
    links into [<config_dir>/official-clients/muse-unpacked], which every such
    host shares. Removing [home] removes the links and leaves the shared
    folder.

    What muse does with the links (echo provider, 2026-12-22): the first host
    fills the skills folder and later ones read it. The plugin cache stays
    empty in 1.5.0 and 1.5.1, since muse writes no plugin through a link, so
    these hosts run without muse's built-in plugins (29 in 1.5.0). The plugins
    are skills that work through muse's own tools, and the hosts that share
    today, Fusion seats and reviewers, have none. A host without the plugins
    offered the same commands and logged the same session as one with them.
    Four hosts that started together on an empty shared folder, and one
    started after another was killed while it unpacked, left the same files
    as a single start. muse 1.5.1 on a folder that 1.5.0 had filled wrote ten
    files over and left the two that only 1.5.0 has.

    A Keeper's kept [HOME] has its own copy instead: its host may run tools
    that write there. [config_dir] is the user's MASC config directory, made
    when missing; the folders under it are made [0700]. [Error] when a folder
    on the way is not a folder, a shared folder cannot be written, or a file
    operation fails. [home] then has neither link, so the host unpacks its own
    copy of both; a link that could not be removed is named in the error. *)

type session_cleanup =
  | Resume_folder_missing
  | Listing_failed of string * string
  | Cleaned of { removed : int; kept : int; failures : (string * string) list }

val remove_unnamed_sessions
  :  home:string
  -> named:string list
  -> resumed_session:string option
  -> session_cleanup
(** Remove every session saved in [home] whose id is not in [named], with what
    muse makes from its sessions and makes again: the session index, the logs
    that name it and the view folders. [home] is a Keeper's kept home with no
    host in it.

    muse saves each session it opens and removes none: a host of 1.5.5 offers
    no ACP request for that, and its own [session_retention_days] setting
    removed nothing at an ACP start.

    A saved session is a folder at [sessions/YYYY/MM/DD/<session id>] in muse's
    data folder, [.local/share/muse], its id a UUID. Nothing else is taken for
    one, no link is followed, and nothing at all is removed when [named] holds
    every saved session.

    When this turn resumes a session, keep it. If its folder is missing
    or listing fails, leave all sessions, indexes and views untouched.
    A fresh start has [resumed_session = None]. Counts cover session
    folders alone. Failures include index and view paths too. *)

val variables_left_out : string list
(** [XDG_CONFIG_HOME], [XDG_DATA_HOME], [XDG_STATE_HOME], [CODEX_HOME],
    [CLAUDE_CONFIG_DIR] and [TBH_USER_SKILLS_HOME]: the variables muse 1.4.25
    reads to find a settings, data, skill or rules folder outside [HOME]. *)

val host_environment : home:string -> string array -> string array
(** [env] without {!variables_left_out}, with [HOME] set to [home]. *)
