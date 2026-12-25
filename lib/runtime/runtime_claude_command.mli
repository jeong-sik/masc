(** How Claude Code is started: its configuration, environment, command line, and which notations of a prompt it may read. *)

val autocompact_window_floor_tokens : int
(** The smallest window [--autocompact] takes: 100,000 tokens. The client
    documents no meaning for a smaller value. *)

(** The point, in tokens, where the client compacts its conversation. *)
type autocompact_window = private int

val autocompact_window : int -> (autocompact_window, string) result
(** [Error] for a value below {!autocompact_window_floor_tokens}: the client
    takes no such window. Runtime config load refuses such a declaration
    through this function. *)

type config =
  { cli_path : string
    (** The client command. {!Runtime_claude_auth_status.probe_subscription} and {!Runtime_claude_code.run_turn} look for it at
        each start ({!Runtime_official_cli_install.spawn_path}). *)
  ; cwd : string
  ; model : string option
  ; system_prompt : string option
    (** [None] omits [--system-prompt], which is what leaves the CLI's
        built-in prompt in place; [Some text] passes the flag and replaces
        that prompt entirely. "" is not a way to spell [None]: the client
        reads any string as the prompt, so an empty one replaces the built-in
        prompt with nothing rather than keeping it. A caller that wants the
        built-in prompt plus its own text needs a different flag
        ([--append-system-prompt]), which this client does not send.
        On a [Resume] the client sends the system prompt it recorded at the
        session's first launch until the conversation is compacted
        ([--system-prompt-snapshot on], which [command] always passes), so
        text placed here on a
        resume does not reach the model before then. *)
  ; admission_timeout_s : float
    (** Finite bound for the post-spawn initialize exchange and callbacks
        before the user turn is written. It is the only window: once the user
        message is written the turn ends on the client's terminal result, its
        exit, the owner's cancel or a protocol error. *)
  ; native : Runtime_native_tools.posture
    (** How much of the CLI's built-in tool surface this turn may use.
        Built-in calls run inside the client and never reach the
        MASC approval gate, so the keeper layer admits [Native_full] only
        for Yolo keepers. *)
  ; output_schema : Yojson.Safe.t option
    (** JSON Schema the CLI enforces on the turn's final answer
        ([--json-schema]). The mechanism is validation with a re-prompt, not
        constrained decoding: the client checks its own answer and tries again,
        and gives up with subtype [error_max_structured_output_retries].
        [None] leaves the answer unfenced, which is what every caller did
        before this field existed. *)
  ; autocompact_window : autocompact_window option
    (** [--autocompact <tokens>] on start and resume. A runtime passes its
        resolved window ({!Runtime_instance.max_context_of_runtime}), so the
        client compacts at the window runtime.toml declares, wherever the
        declaration sits. [None] leaves the client's own point: about 967K
        tokens for a 1M-window model. Only a short one-off session (a probe)
        passes [None]. *)
  ; git_author_environment : (string * string) list
    (** Set on the turn's client over the environment it inherits
        ({!Runtime_child_environment.set}): the names its git commits carry.
        A Keeper's turn gives the Keeper's names
        ([Keeper_official_client_host.git_author_environment]). [[]] leaves
        the client the git identity it inherits. *)
  ; mcp_servers : Runtime_external_mcp_server.t list
    (** Remote MCP servers this launch adds next to masc's, passed in
        [--mcp-config] as HTTP servers with every tool allowed. The client signs
        in from its own account home; masc holds no token for them. Their calls
        do not reach masc tool handlers or the Gate. [[]] for every launch that
        is not a Keeper turn. *)
  }

val default_config : cwd:string -> config

(** What the client does by itself with two notations of a prompt before the
    request: an [@path] attaches the file or the listing of the directory it
    names, as the user of the server process can read it, and a leading
    [/name] runs a command or a skill of the client. {!Runtime_claude_code.run_turn} decides it
    from the account and [config.native]. *)
type prompt_notations =
  | Mentions_and_commands
      (** Both: a [Native_read] or [Native_full] turn on an account that may
          read natively. *)
  | Commands_only
      (** [@path] stays text ([CLAUDE_CODE_DISABLE_FILE_MENTIONS=1]): a
          [Native_none] turn, whose reads go through MASC tools only. *)
  | Plain_text
      (** Both stay text ([--disable-slash-commands] as well): an account
          {!Runtime_account_access.authorize_native_for_account} refuses
          [Native_read], a person's or an operator's while runtime roots of
          persons remain. *)

val cli_admitted_reasoning_effort :
  Llm_provider.Reasoning_effort.t -> Llm_provider.Reasoning_effort.t
(** Admit the canonical effort to Claude Code's CLI vocabulary: [Minimal]
    becomes [Low] and [Ultra] becomes [Max]. Other declared values stay exact.
    [command] rejects either unsupported value if a caller skips admission. *)

val takes_effort : Llm_provider.Reasoning_effort.t -> bool
(** Whether the client has a flag for the effort. The model behind it may take
    less. *)

val command :
  system_prompt_file:string option ->
  prompt_notations:prompt_notations ->
  config ->
  dynamic_tools:Runtime_claude_turn.dynamic_tool list ->
  reasoning_effort:Llm_provider.Reasoning_effort.t option ->
  session_mode:Runtime_claude_turn.session_mode ->
  session_id:string ->
  (string list, Runtime_claude_error.error) result
(** Build CLI argv from the prepared replacement file. A configured prompt
    requires a file; an unset prompt requires None. Prompt bytes never occupy argv.
    Exposed because the flag set is a
    contract with the installed client — tests pin how [config.native]
    selects [--tools] and what [--allowedTools] pre-approves.
    Every launch passes [--mcp-config] with [--strict-mcp-config], so the
    MCP servers of the launch are exactly those masc names: the masc server
    when [dynamic_tools] is non-empty, none when it is empty. Servers and
    connectors registered on the client's account never load.
    [Start] passes [--session-id] with [session_id], [Start_unsaved] passes
    that and [--no-session-persistence], and [Resume] passes [--resume] with
    the id it carries.
    [Plain_text] adds [--disable-slash-commands]; the mention switch of
    [prompt_notations] is an environment variable, set at the spawn. *)

val client_environment : 'a Runtime_account_access.authorized -> string array

val prompt_notations :
  'a Runtime_account_access.authorized -> Runtime_native_tools.posture -> prompt_notations

val prompt_notation_environment : prompt_notations -> (string * string) list

val mcp_startup_environment : config -> (string * string) list

val reasoning_args :
  Llm_provider.Reasoning_effort.t option -> (string list, Runtime_claude_error.error) result

val validate_process_config : config -> (unit, Runtime_claude_error.error) result

val find_program : command:string -> (string, Runtime_official_cli_install.path_error) result

val with_program : clock:_ Eio.Time.clock -> config -> (config, Runtime_claude_error.error) result
(** [config] with the path {!find_program} finds. The search waits for a free
    worker, at most [admission_timeout_s], and then fails with [Timeout]. *)
