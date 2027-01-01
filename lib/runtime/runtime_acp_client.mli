(** Starts an ACP host and runs prompts on it. *)

val record_observed_image_prompt : driver:Runtime_acp_driver.driver -> cli_path:string -> bool -> unit
(** Record the live [agentCapabilities.promptCapabilities.image] value observed
    from an ACP [initialize] handshake for [(driver, cli_path)]. Consulted by
    {!Runtime_instance.effective_media_capabilities}. *)

val observed_image_prompt : driver:Runtime_acp_driver.driver -> cli_path:string -> bool option
(** Last live [promptCapabilities.image] observed for [(driver, cli_path)],
    or [None] before any handshake has completed for that command. *)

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
  | Session_update_unconfirmed
      (** An ACP compaction has no usable final status. *)
  | Occupancy_decreased
      (** The session may have lost held inputs. A smaller count alone
          cannot distinguish compaction from another context change. *)
  | Muse_journal_unreadable of Runtime_muse_session_log.error
  | Kimi_application_unconfirmed
      (** The journal has a compaction signal without an observed application
          to the main agent's context. *)
  | Kimi_session_record_unreadable of Runtime_kimi_session_log.error

val compaction_unknown_to_string : compaction_unknown -> string

(** What the host reported about compaction during the prompt. *)
type 'cause observation = 'cause Runtime_context_laws.compaction =
  | No_compaction_observed
  | Compacted
      (** An ACP completion or a host journal recorded a compaction. *)
  | Compaction_unknown of 'cause
      (** Context retention cannot be established. *)

type context_compaction = compaction_unknown observation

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
  ; media_outputs : Runtime_acp_media.media_output list
    (** Decoded image chunks emitted during the prompt (from [agent_message_chunk]
        and [tool_call_update]), in observation order. *)
  ; usage : Runtime_acp_usage.usage
  ; usage_source : usage_source
  ; context_compaction : context_compaction
  ; tool_calls_observed : int
  ; wall_duration_s : float
  }

val image_input_unsupported_detail : Runtime_acp_driver.driver -> string
(** Canonical refusal detail when an ACP server advertises
    [agentCapabilities.promptCapabilities.image = false]. *)

val prompt_text_bytes : Runtime_acp_protocol.prompt_block list -> int
(** The bytes of the [Text_block]s as they are sent, broken UTF-8 replaced:
    the size {!validate_prompt_blocks} checks against the driver's
    {!Runtime_acp_driver.message_limit}. *)

val validate_prompt_blocks
  :  driver:Runtime_acp_driver.driver
  -> capabilities:Runtime_acp_protocol.agent_capabilities
  -> Runtime_acp_protocol.prompt_block list
  -> (unit, Runtime_acp_error.error) result
(** Before sending JSON-RPC: refuse with {!Runtime_acp_error.Message_over_client_limit} when
    the bytes of the [Text_block]s are over the driver's {!Runtime_acp_driver.message_limit}.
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
  -> ?kept_home:string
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
    another policy names its use, as a panel seat does. Other drivers ignore
    [grok_host_use].

    [kept_home] is the Keeper's own folder for this driver, which outlives the
    host. An Antigravity host takes it as its [--gemini-dir] and leaves only
    its conversations there ({!Runtime_antigravity_kept_dir}), so a later host
    given the same folder can resume them; given none, its folder is made for
    it and removed with it. Muse Code takes it as described next. Other
    drivers ignore it.

    A Muse Code host starts with [HOME] set to [kept_home], the Keeper's own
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
    [Invalid_config] with nothing spawned.

    A Kimi Code or Mistral Vibe host saves its session in a folder made for
    this host ({!Runtime_acp_home}), so the session ends with the host. A
    folder that cannot be prepared returns [Invalid_config] with nothing
    spawned. With [keeps_session] (default [false]) it saves in the operator's
    own folder, where a later start can load it. Other drivers ignore
    [keeps_session].

    The folders made for one host are the [--gemini-dir] of an Antigravity host
    given no [kept_home] (given one, what it leaves there besides its
    conversations), the
    [HOME] made for a Grok Build host or a Muse Code host given no
    [kept_home], the folder a session that is not kept is saved in, and [remove_with_host],
    folders the caller made for this host alone. Once the host's fiber has reaped the child (or never spawned
    it), they are removed, the result goes to [on_host_event] as
    [Host_ended], and only then can {!Runtime_acp_connection.close_awaiting_reap} return it.
    In a temporary client home, owned read-only package directories are
    removed by descriptor. The operator's linked settings, kept homes and
    caller-supplied working folders never receive that permission change. A host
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
  -> ?on_prompt_write_start:(unit -> unit)
  -> ?on_prompt_sent:(unit -> unit)
  -> ?on_prompt_delivery_unknown:(unit -> unit)
  -> ?permission_policy:Runtime_acp_permission.permission_policy
  -> ?on_event:(Runtime_acp_protocol.stream_event -> unit)
  -> ?prior_context_used:int
  -> ?project_context:(Runtime_acp_compaction.t -> Runtime_acp_protocol.prompt_block list option)
  -> unit
  -> (prompt_result, Runtime_acp_error.error) result
(** [before_send] can refuse the prompt under the writer lock.
    [on_prompt_write_start] runs under that lock after admission and just
    before writing the line. It must neither raise nor yield. The
    [on_prompt_sent] notification follows a completed line write.
    [on_prompt_delivery_unknown] runs if the write started and failed.

    Execute one [session/prompt] turn on an existing ACP session, streaming
    [session/update] notifications to [on_event] and answering server-initiated
    [session/request_permission] requests according to [permission_policy].
    The prompt has no silence deadline: an agent that is thinking, running its
    own tool or waiting on its provider may send nothing for a long time. It
    ends when the agent answers, when the agent refuses a line it could not
    read (an error whose id is null ends every request that waits), when the
    agent's stdout closes
    ([Process_exited] carrying the {!Runtime_acp_error.activity_trace} at that moment), or when
    the calling fiber is cancelled, which sends [session/cancel]. No other
    request ([initialize], [session/new], [session/load], [session/resume],
    [session/set_*]) has a silence deadline either; the read of a Vibe plan
    below has one. [prior_context_used] is
    the session's last counted occupancy before this prompt. When using ACP
    usage updates to detect compaction, the first update is compared with it.
    [project_context] sees the session's compactions after admission, under
    the writer lock. It can replace the prepared blocks before any bytes go
    out. Replacement blocks pass the same validation. The result counts
    compactions since that choice, or since entry if the callback is absent.

    When Mistral Vibe fails a prompt because its plan covers no more calls, the
    [Rpc_error] carries that as its [refusal], with the time the plan resets.
    The plan's allowance is read on the same session, for at most
    {!Runtime_vibe_allowance.read_timeout_s}, when the error names no cause or
    leaves the reset out ({!Runtime_vibe_allowance.named_cause}). *)

(** {1 Pure helpers exposed for testing} *)

module For_testing : sig
  val occupancy_fell : prior_context_used:int option -> int list -> bool
  val max_ndjson_line_bytes : int

  type ndjson_read =
    | Ndjson_line of string
    | Ndjson_eof
    | Ndjson_line_too_long of { max_bytes : int }

  val read_ndjson_line : max_bytes:int -> Eio.Buf_read.t -> ndjson_read
  val ndjson_line_too_long_detail : max_bytes:int -> string
end
