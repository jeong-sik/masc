(** What a Codex app-server run is set up with: the account, the thread, the sandbox posture and the waiting times. *)

type subscription =
  | Chatgpt of { plan_type : string; email : string option }
  | Api_key
  | Provider_managed
  | Amazon_bedrock

type probe_result =
  { subscription : subscription
  ; user_agent : string option
  }

(** An account a CLI may start on ({!Runtime_account_access.authorize}). Every
    function that starts the app-server takes one; the config holds no
    account. *)
type authorized_account =
  Runtime_official_account.codex Runtime_account_access.authorized

(** The folders a [Native_full] shell may not read, and the [HOME] its
    commands have, which they may read and write even under a refused folder.
    A Keeper's turn refuses the workspace's [.masc], the user's MASC config
    directory and the account home, and gives the Keeper's own folder as
    [home] ([Keeper_native_cwd.codex_shell_home]); the turn's workspace roots
    are always reopened. Only the commands have this [home]: the app-server
    has the [user_home] of its {!config}.
    On both Linux and macOS, when the nearest of these folders holding the
    client's {!executable_folder} is a refused folder [R]:
    - if [executable_folder] equals [R], starting the client fails with
      [Invalid_config] before spawning rather than reopening [R];
    - if [executable_folder] lies strictly inside [R], [R] is replaced by deny
      entries for its siblings along the directory spine down to
      [executable_folder] (plus Codex runtime state entries when [R] is a
      Codex home), leaving [executable_folder] read-only under [:workspace]. *)
type full_shell_boundary =
  { refused : string list
  ; home : string
  }

type config =
  { cli_path : string
    (** The client command. A bare name is found on [PATH]
        ({!Runtime_official_cli_install.spawn_path}); the client is started by
        the real path the command resolves to, because Codex's file-system
        sandbox helper runs the client again by the path it was started
        with, and a link there stops the session. *)
  ; isolated_home : string option
    (** Private CODEX_HOME that {!Runtime_verification_codex_home.prepare}
        made for verification, with projected auth and provider
        configuration. Its CLI overrides apply only here. The
        app-server starts with the environment of the authorized account and
        this home as its CODEX_HOME
        ({!Runtime_official_account.private_codex_environment}). [None]
        starts the client on the account home and turns off each MCP server
        that home's config.toml declares; a config.toml that cannot be read
        or parsed fails as config. *)
  ; model : string option
  ; speed : Runtime_speed.t option
    (** The speed to ask for this turn. [None] sends nothing, and the turn runs
        at the speed of its thread, which no turn's speed changes. *)
  ; context_window : int option
    (** Resolved MASC model window, passed to the actual client on both start
        and resume. [None] preserves the selected account's Codex setting. *)
  ; developer_instructions : string option
  ; native : Runtime_native_tools.posture
    (** Built-in tool posture: [Native_read] maps to MASC's
        [masc-keeper-read] permissions profile, which reads the workspace
        roots and the minimal system set only, and [Native_full] to
        [masc-keeper-full], the vendor's [:workspace] with
        [full_shell_boundary] applied. Both are defined on the client's
        command line and sent as [thread/start]'s [permissions], not values
        of the CLI's [SandboxMode] vocabulary, which belongs to the [sandbox]
        field this client never sends. [Native_none] starts the thread with
        [isolatedDynamicTools], for a run that takes every tool from MASC:
        the model is offered the turn's dynamic tools and nothing else, and
        Codex reads no AGENTS.md, starts no MCP server and runs no hook of
        the home. [developer_instructions] is then sent as the thread's
        [baseInstructions]. Codex isolates a new ephemeral thread only, so
        [Native_none] on a [Persistent] thread fails as config, and a Codex
        whose [thread/start] answer does not confirm the isolation fails the
        turn with {!constructor:Thread_not_isolated} before any input.
        [Native_full] fails as config without [full_shell_boundary]. *)
  ; admission_timeout_s : float
    (** Finite bound for post-spawn subscription/account checks, thread
        creation, history injection, the complete [turn/start] write, and
        every later stdin write. No read after the [turn/start] write waits
        under a window: the turn ends on [turn/completed], the client's exit,
        the owner's cancel or a protocol error. *)
  ; output_schema : Yojson.Safe.t option
    (** JSON Schema for the turn's final assistant message, sent as
        [outputSchema] on the v2 [turn/start] request. The flag documented for
        [codex exec] is a different surface; this transport speaks the
        app-server protocol, whose own generated schema declares the field.
        The schema binds the message itself, so unlike the Antigravity adapter
        there is no separate structured field to prefer. *)
  ; git_author_environment : (string * string) list
    (** Set on the app-server over the environment of its account
        ({!Runtime_child_environment.set}): the names its git commits carry.
        A Keeper's turn gives the Keeper's names
        ([Keeper_official_client_host.git_author_environment]). [[]] leaves
        the app-server the git identity it inherits. *)
  ; user_home : string option
    (** The [HOME] the app-server starts with, set over the environment of
        its account as [git_author_environment] is. Codex reads
        [$HOME/.agents/skills] as a user skill root, and runs the user's shell
        and git by itself, outside its sandbox, which start programs that
        files in [HOME] name. So no command of a turn may write this folder:
        a [Native_full] shell has the [home] of [full_shell_boundary]. A
        Keeper's turn gives a folder of the Keeper's own
        ([Keeper_native_cwd.codex_client_home]), so the session lists no skill
        the operator installed in the server's HOME (#55195). [CODEX_HOME],
        where the login is, does not change. [None] leaves the app-server the
        HOME of the server. *)
  ; full_shell_boundary : full_shell_boundary option
    (** Required for [Native_full], the one posture that selects the full
        profile. *)
  }

val default_config : unit -> config

type thread_mode =
  | Start
  | Resume of { thread_id : string }

type thread =
  | Ephemeral
  (** [thread/start] with [ephemeral: true]. Codex writes no rollout file, no
      [threads] row and no turn history for it, so no later call can resume
      it. For a caller that never continues the conversation. *)
  | Persistent of thread_mode
  (** A thread on disk: [Start] opens one that a later [Resume] continues. *)

type receive_phase =
  | Awaiting_admission
  | Turn_dispatched

val window_for_phase : config -> receive_phase -> float option

val thread_is_ephemeral : thread -> bool
