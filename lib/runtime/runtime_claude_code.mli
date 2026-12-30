(** Starts the official Claude Code CLI and runs one turn on it.

    This is not an Anthropic HTTP provider: the credential and routing
    variables of the environment go to the official CLI alone. Claude Code owns
    authentication, its session and the model loop. MASC owns the child's
    lifetime, the SDK-control and MCP bridge, and what the turn reports. *)

val validate_turn_inputs :
  dynamic_tools:Runtime_claude_turn.dynamic_tool list ->
  images:Runtime_claude_turn.image_input list ->
  (unit, Runtime_claude_error.error) result
(** Check the tool names and images before a login probe, even when the
    caller defers composing its prompt until the account is admitted. *)

val validate_prompt :
  Runtime_claude_command.config -> session_mode:Runtime_claude_turn.session_mode -> prompt:string -> (unit, Runtime_claude_error.error) result
(** Check the process settings, session and composed prompt. {!validate_turn}
    combines this check with {!validate_turn_inputs}. *)

val validate_turn :
  ?dynamic_tools:Runtime_claude_turn.dynamic_tool list ->
  ?session_mode:Runtime_claude_turn.session_mode ->
  Runtime_claude_command.config ->
  prompt:string ->
  images:Runtime_claude_turn.image_input list ->
  (unit, Runtime_claude_error.error) result

val purge_project :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:Runtime_claude_account.authorized_account ->
  cli_path:string ->
  timeout_s:float ->
  project:string ->
  Runtime_claude_project_purge.project_purge
(** Deletes what Claude Code keeps of [project] in the home of [account]: its
    transcripts, tasks, file history and its entry in [.claude.json]
    ({{:https://code.claude.com/docs/en/cli-reference} claude purge}). Old
    copies of [.claude.json] under [backups/] can keep the entry until they
    rotate out. [project] is the real path the turns of the project started
    in. [cli_path] is the client command, looked for as a turn does. It asks [claude --version] first, and starts [claude purge --yes]
    only on 2.1.288 or later, with the environment of a turn and no settings
    layer. [timeout_s] bounds the two together, and before them the look for
    the command. [cwd] is where the CLI starts
    and the directory capability its stdout file is opened through, as for
    {!Runtime_claude_auth_status.probe_subscription}. *)

val with_system_prompt_file
  :  with_admission_timeout:((unit -> string) -> string)
  -> string option
  -> (string option -> 'a)
  -> 'a
(** [with_system_prompt_file ~with_admission_timeout (Some contents) use]
    writes [contents] to a new file only its owner can read, calls [use] with
    the file's absolute path, and removes the file when [use] returns, raises
    or is cancelled. The write waits for a free worker, so it runs inside
    [with_admission_timeout]. [None] makes no file. Exposed so a test can hold
    what stays on disk. *)

val run_turn :
  ?on_protocol_result:((Runtime_claude_turn.turn_result, Runtime_claude_error.error) result -> unit) ->
  (* Called at most once, when the protocol returns a typed result,
     before closing stdin and reaping the child. Local admission and
     exceptions can bypass this callback. Cleanup can still interrupt
     the call. This observer runs synchronously. *)
  ?dynamic_tools:Runtime_claude_turn.dynamic_tool list ->
  ?reasoning_effort:Llm_provider.Reasoning_effort.t ->
  ?session_mode:Runtime_claude_turn.session_mode ->
  ?admitted_subscription:Runtime_claude_account.subscription ->
  ?on_spawned:(unit -> unit) ->
  ?on_prompt_write_start:(unit -> unit) ->
  (* Runs after admission, immediately before the turn input write. May
     precede an interrupted write. Must neither raise nor yield. *)
  ?on_prompt_sent:(unit -> unit) ->
  (* Called after the complete turn-input message is written to the CLI.
      This is transport evidence, not provider acceptance. Never called for
      preparation, spawn, handshake, or incomplete input-write failures. *)
  ?on_prompt_delivery_unknown:(unit -> unit) ->
  (* Called when the write of that message began and did not finish, before the
     turn ends. The client may have read the message. [on_prompt_sent] is not
     called for it. *)
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  ?on_session_ready:(session_id:string -> (unit, string) result) ->
  ?on_turn_starting:(session_id:string -> (unit, string) result) ->
  ?authorize_input:(unit -> (unit, string) result) ->
  (* If supplied, check before starting the client with its system prompt
     and again after initialization and serialization, before the user write. *)
  ?on_turn_started:(session_id:string -> turn_id:string -> (unit, string) result) ->
  ?on_terminal_received:(unit -> unit) ->
  (* Called after the result's session/turn identity is validated, before any
     result observers or state callbacks. It does not certify acceptance. *)
  ?on_stream_event:(Runtime_claude_stream_event.stream_event -> unit) ->
  (* An exception it raises, other than a cancellation or an operator
     interrupt, is logged and the turn goes on. *)
  account:Runtime_claude_account.authorized_account ->
  Runtime_claude_command.config ->
  prompt:string ->
  images:Runtime_claude_turn.image_input list ->
  (Runtime_claude_turn.turn_result, Runtime_claude_error.error) result
(** Execute one turn through Claude Code's stream-json control protocol.

    Supported API-key, token and routing environment variables are preserved.
    Preflight uses the same settings isolation as the turn; credential validity
    and selected-model access are established by the actual turn.

    The client reads the notations of [prompt] itself, whatever
    [config.native] grants ({!Runtime_claude_command.prompt_notations}). A [Native_none] turn starts
    the client with [@path] mentions off, so the model gets the path, not the
    file or the listing. On an account where
    {!Runtime_account_access.authorize_native_for_account} refuses
    [Native_read], the commands of the client are off too. *)
