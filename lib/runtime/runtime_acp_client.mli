(** Starts an ACP host and runs prompts on it. *)

val record_observed_image_prompt : driver:Runtime_acp_protocol.driver -> cli_path:string -> bool -> unit
(** Record the live [agentCapabilities.promptCapabilities.image] value observed
    from an ACP [initialize] handshake for [(driver, cli_path)]. Consulted by
    {!Runtime_instance.effective_media_capabilities}. *)

val observed_image_prompt : driver:Runtime_acp_protocol.driver -> cli_path:string -> bool option
(** Last live [promptCapabilities.image] observed for [(driver, cli_path)],
    or [None] before any handshake has completed for that binary. *)

(** Where [prompt_result.usage] came from. *)
type usage_source =
  | Usage_from_acp
      (** What the host sent over ACP. A host with no token counts there
          leaves them zero. *)
  | Usage_from_muse_journal of Runtime_muse_session_log.turn
      (** The token counts of the host's journal replace the ones in [usage];
          the context window stays the one the host sent over ACP, except
          that the input of the last request stands in for an occupancy the
          host did not send. The turn keeps the split between the model
          requests, the approval reviews and the observers that [usage] adds
          up. *)
  | Usage_unreadable of Runtime_muse_session_log.error
      (** The host's profile says its counts are in its journal and they could
          not be read. [usage] holds what the host sent over ACP, which for
          the Muse host is no token count at all. *)

(** Why {!prompt} cannot tell whether the host compacted its session. *)
type compaction_unknown =
  | Muse_journal_unreadable of Runtime_muse_session_log.error
  | Kimi_session_record_unreadable of Runtime_kimi_session_log.error

val compaction_unknown_to_string : compaction_unknown -> string

(** Whether the host shrank the session during the prompt, so that it no
    longer holds what was sent before as it was sent. *)
type context_compaction =
  | Not_compacted
  | Compacted
      (** A Muse prompt says so in its journal: a
          [context_compaction_installed] record of its runs. Over ACP, a counted
          [usage_update.used] lower than the one before it, the first compared
          with [prior_context_used]. A Kimi Code prompt also says so when its
          session record gained a [full_compaction.begin] or a
          [context.apply_compaction] record. *)
  | Compaction_unknown of compaction_unknown
      (** The record that would say it could not be read. *)

type prompt_result =
  { session_id : string
  ; stop_reason : Runtime_acp_protocol.stop_reason
  ; text : string
    (** Every message chunk of the turn, in order. *)
  ; final_message : string
    (** The last assistant message: the chunks that share the last [messageId]
        of the turn. A host that narrates before it calls a tool puts that
        narration in an earlier message, so a caller that reads an answer takes
        this field. Equal to [text] when no chunk carries an id. *)
  ; thought : string
  ; media_outputs : Runtime_acp_protocol.media_output list
    (** Decoded image chunks emitted during the prompt (from [agent_message_chunk]
        and [tool_call_update]), in observation order. *)
  ; usage : Runtime_acp_protocol.usage
  ; usage_source : usage_source
  ; context_compaction : context_compaction
  ; tool_calls_observed : int
  ; wall_duration_s : float
  }

val image_input_unsupported_detail : Runtime_acp_protocol.driver -> string
(** Canonical refusal detail when an ACP server advertises
    [agentCapabilities.promptCapabilities.image = false]. *)

val prompt_text_bytes : Runtime_acp_protocol.prompt_block list -> int
(** The bytes of the [Text_block]s as they are sent, broken UTF-8 replaced:
    the size {!validate_prompt_blocks} checks against the driver's
    {!message_limit}. *)

val validate_prompt_blocks
  :  driver:Runtime_acp_protocol.driver
  -> capabilities:Runtime_acp_protocol.agent_capabilities
  -> Runtime_acp_protocol.prompt_block list
  -> (unit, Runtime_acp_error.error) result
(** Before sending JSON-RPC: refuse with {!Message_over_client_limit} when
    the bytes of the [Text_block]s are over the driver's {!message_limit}.
    Then gate [Image_block] emission on [capabilities.image_prompt] and
    validate image media types and base64 payloads via
    {!Runtime_official_client_tool.validate_image_inputs}. *)

val foreground_process_mgr
  :  clock:_ Eio.Time.clock
  -> ?grace_seconds:float
  -> unit
  -> Eio_unix.Process.mgr_ty Eio.Resource.t
(** Build a process-group-isolated {!Posix_spawn_process_mgr} foreground process
    manager suitable for {!start}, ensuring ACP subprocesses and any spawned
    grandchildren are reaped via [killpg SIGTERM -> grace -> SIGKILL]. *)

val start
  :  ?on_initialize_error:(Runtime_acp_error.error -> unit)
  -> sw:Eio.Switch.t
  -> proc_mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t
  -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> ?fs:Eio.Fs.dir_ty Eio.Path.t
  -> config:Runtime_acp_protocol.config
  -> ?mcp_server:Runtime_acp_protocol.mcp_http_server
  -> ?native_posture:Runtime_native_tools.posture
  -> ?grok_host_use:Runtime_grok_home.host_use
  -> ?muse_home:string
  -> ?keeps_session:bool
  -> ?remove_with_host:string list
  -> ?on_host_event:(Runtime_acp_host_folders.host_event -> unit)
  -> unit
  -> (Runtime_acp_connection.t, Runtime_acp_error.error) result
(** Spawn the persistent ACP CLI child under [sw], register cleanup on [sw],
    and complete the ACP v1 [initialize] handshake. [on_initialize_error]
    observes a returned handshake error before closing the process.
    Preparation errors and cancellation do not run the observer.
    The agent must select the
    supported integer [protocolVersion]. A malformed or incompatible version
    closes the child and returns a [Protocol_error] at [initialize] before its
    capabilities are recorded. When [fs] is supplied, the
    child's working directory is resolved directly via [fs / config.cwd]
    without requiring a global [Eio_context]. When [native_posture] is
    supplied, Antigravity [settings.json] enforces posture-specific write,
    command, and [cwd] read denies and Kimi suppresses [--skills-dir] under
    [Native_none]. [muse acp] is started with [-c run.toolset] naming the
    tools [native_posture] allows and, when [mcp_server] lists any tool, the
    tools of that server; the host runs some native tools without a
    permission request, so refusing requests could not keep them off.

    A Kimi host at [Native_none] first gets
    {!Runtime_kimi_agent_profile.masc_only} written into [config.cwd], which
    must be an empty folder; a failed write returns [Invalid_config] and no
    host is spawned.

    A Grok Build host gets its own [HOME] holding the files of
    {!Runtime_grok_home.prepare}, whose agent profile lists the tools the host
    offers for [grok_host_use]. A start that gives none is a Keeper's
    ([Keeper_turn native_posture]); a run whose prompts are answered with
    another policy names its use, as Fusion does. Other drivers ignore
    [grok_host_use].

    A Muse Code host starts with [HOME] set to [muse_home], the Keeper's own
    folder ([Keeper_native_cwd.muse_home]), or, when none is given, to an
    empty folder made for it and removed with it. Unless its posture is
    [Native_full], {!Runtime_muse_home.share_unpacked} links that folder to a
    shared copy of the skills muse would unpack from its own binary on every
    start, and the host does without muse's built-in plugins; when it cannot, a
    warning says why and the host unpacks its own copy of both.
    The variables of
    {!Runtime_muse_home.variables_left_out} are removed from its environment,
    and {!Runtime_muse_home.prepare} places the links to the operator's
    sign-in in that [HOME] first; a [HOME] it cannot prepare returns
    [Invalid_config] with nothing spawned. Other drivers ignore
    [muse_home].

    A Kimi Code or Mistral Vibe host saves its session in a folder made for
    this host ({!Runtime_acp_home}), so the session ends with the host. A
    folder that cannot be prepared returns [Invalid_config] with nothing
    spawned. With [keeps_session] (default [false]) it saves in the operator's
    own folder, where a later start can load it. Other drivers ignore
    [keeps_session].

    The folders made for one host are its [--gemini-dir] (Antigravity), the
    [HOME] made for a Grok Build host or a Muse Code host given no
    [muse_home], the folder a session that is not kept is saved in, and [remove_with_host],
    folders the caller made for this host alone. Once the host's fiber has reaped the child (or never spawned
    it), they are removed, the result goes to [on_host_event] as
    [Host_ended], and only then can {!close_awaiting_reap} return it. A host
    whose child is never reaped keeps them. A start that fails before it
    forks that fiber sends no event; the folders it made itself go with
    [sw], and [remove_with_host] stays the caller's. [on_host_event] runs on
    that fiber and must not raise. A removal that raises anything but a file
    system error leaves its folder, with the exception as its detail, and
    the fiber raises that exception after the reap is resolved, which fails
    [sw]. *)

val prompt
  :  Runtime_acp_connection.t
  -> session_id:string
  -> blocks:Runtime_acp_protocol.prompt_block list
  -> ?before_send:(unit -> (unit, string) result)
  -> ?on_prompt_sent:(unit -> unit)
  -> ?permission_policy:Runtime_acp_permission.permission_policy
  -> ?on_event:(Runtime_acp_protocol.stream_event -> unit)
  -> ?prior_context_used:int
  -> unit
  -> (prompt_result, Runtime_acp_error.error) result
(** [before_send] can refuse the prompt under the writer lock. The
    [on_prompt_sent] notification follows a completed line write.

    Execute one [session/prompt] turn on an existing ACP session, streaming
    [session/update] notifications to [on_event] and answering server-initiated
    [session/request_permission] requests according to [permission_policy].
    The prompt has no silence deadline: an agent that is thinking, running its
    own tool or waiting on its provider may send nothing for a long time. It
    ends when the agent answers, when the agent refuses a line it could not
    read (an error whose id is null ends every request that waits), when the
    agent's stdout closes
    ([Process_exited] carrying the {!activity_trace} at that moment), or when
    the calling fiber is cancelled, which sends [session/cancel]. No other
    request ([initialize], [session/new], [session/load], [session/resume],
    [session/set_*]) has a silence deadline either. [prior_context_used] is
    the session's last counted occupancy before this prompt. When using ACP
    usage updates to detect compaction, the first update is compared with it. *)

(** {1 Pure helpers exposed for testing} *)

module For_testing : sig
  val occupancy_fell : prior_context_used:int option -> int list -> bool

  val build_environment
    :  base_env:string array
    -> driver:Runtime_acp_protocol.driver
    -> extra_strip_env:string list
    -> string array

  (** {!build_environment} plus the variables the host takes its native
      posture through: Vibe's [VIBE_ENABLED_TOOLS] tool allowlist for
      [Native_none] and [Native_read] (and for no posture), none for
      [Native_full] or for another driver. [git_author_environment] is set
      last, over any entry of the same name. [start] spawns the host with it. *)
  val host_environment
    :  base_env:string array
    -> driver:Runtime_acp_protocol.driver
    -> extra_strip_env:string list
    -> git_author_environment:(string * string) list
    -> ?mcp_server:Runtime_acp_protocol.mcp_http_server
    -> Runtime_native_tools.posture option
    -> string array

  val build_argv
    :  ?native_posture:Runtime_native_tools.posture
    -> ?mcp_server:Runtime_acp_protocol.mcp_http_server
    -> Runtime_acp_protocol.config
    -> temp_gemini_dir:string option
    -> string list
  val utf8_safe_suffix : max_bytes:int -> string -> string
  val redact_stderr_text : ?extra_secrets:string list -> string -> string
  val should_allow_permission
    :  driver:Runtime_acp_protocol.driver
    -> policy:Runtime_acp_permission.permission_policy
    -> title:string
    -> kind:Runtime_acp_protocol.tool_kind option
    -> bool

  val classify_tool_call_json
    :  driver:Runtime_acp_protocol.driver
    -> ?managed_schema_root:string * string
    -> ?mcp_server_name:string
    -> Yojson.Safe.t
    -> Runtime_acp_protocol.tool_call_identity

  val merge_tool_kind : prior:Runtime_acp_protocol.tool_kind option -> incoming:Runtime_acp_protocol.tool_kind option -> Runtime_acp_protocol.tool_kind option
  val choose_permission_option : allow:bool -> Yojson.Safe.t list -> string option
  val parse_config_options : Yojson.Safe.t -> Runtime_acp_protocol.config_option list
  val parse_session_info : Yojson.Safe.t -> (Runtime_acp_protocol.session_info, string) result

  val resolve_model_option_value
    :  driver:Runtime_acp_protocol.driver
    -> requested:Runtime_acp_protocol.model_selection
    -> option:Runtime_acp_protocol.config_option
    -> string option

  val resolve_effort_option_value
    :  driver:Runtime_acp_protocol.driver
    -> requested:Llm_provider.Reasoning_effort.t
    -> option:Runtime_acp_protocol.config_option
    -> string option

  val parse_capabilities : Yojson.Safe.t -> Runtime_acp_protocol.agent_capabilities
  val parse_session_update : driver:Runtime_acp_protocol.driver -> Yojson.Safe.t -> Runtime_acp_protocol.stream_event option
  val parse_prompt_usage : Yojson.Safe.t -> Runtime_acp_protocol.usage

  (** Grok Build's counts from the prompt result's [_meta.usage]. *)
  val parse_grok_prompt_usage : Yojson.Safe.t -> Runtime_acp_protocol.usage

  (** The [HOME], [GROK_HOME] and [GROK_AUTH_PATH] a Grok Build host is
      spawned with: [isolated_home], [isolated_home/.grok], and the
      operator's sign-in file from [env] ([GROK_AUTH_PATH], else
      [$GROK_HOME/auth.json], else [$HOME/.grok/auth.json]). [Error] when
      none is set or the path is relative. *)
  val grok_home_environment
    :  env:string array
    -> isolated_home:string
    -> ((string * string) list, string) result

  (** [args] with [--no-leader --agent-profile profile_path] right after the
      [agent] subcommand. [Error] when [args] has no [agent], or carries any word
      but [--no-auto-update], [agent] and [stdio]. *)
  val grok_agent_args : profile_path:string -> string list -> (string list, string) result

  (** The path in a completed image tool's [rawOutput]
      [{type: "ImageGen"; path; ...}], the form Grok Build answers with. *)
  val host_saved_image_path : Yojson.Safe.t -> string option

  (** The picture at [path], when it is a regular file in
      [<sessions_root>/<one folder>/<session_id>/images/] after both are
      resolved, within the Keeper image byte limit, and its bytes read as an
      image. [Error] says which check refused it. *)
  val read_host_saved_image
    :  sessions_root:string
    -> session_id:string
    -> tool_call_id:string
    -> string
    -> (Runtime_acp_protocol.media_output, string) result

  val parse_stop_reason : string -> Runtime_acp_protocol.stop_reason
  val max_prompt_stream_bytes : int
  val max_ndjson_line_bytes : int

  type ndjson_read =
    | Ndjson_line of string
    | Ndjson_eof
    | Ndjson_line_too_long of { max_bytes : int }

  val read_ndjson_line : max_bytes:int -> Eio.Buf_read.t -> ndjson_read
  val ndjson_line_too_long_detail : max_bytes:int -> string
end
