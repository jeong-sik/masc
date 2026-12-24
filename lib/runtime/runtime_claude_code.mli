(** A single-turn client for the official Claude Code CLI.

    This is not an Anthropic HTTP provider. Supported credential and routing
    environment variables are passed only to the official CLI.
    Claude Code owns authentication, its session and model loop. MASC owns the
    child lifetime, exact SDK-control/MCP bridge, and terminal projection. *)

type authentication = Claude_ai | Api_key | OAuth_token | Third_party

type api_provider = First_party | Bedrock | Vertex | Foundry | Mantle

type subscription = private
  { authentication : authentication
  ; subscription_type : string option
  ; api_provider : api_provider
  }

val authentication_to_string : authentication -> string

type account = Runtime_official_account.claude_code Runtime_official_account.selection

(** An account a CLI may start on ({!Runtime_account_access.authorize}). Every
    function that starts the CLI takes one; the config holds no account. *)
type authorized_account =
  Runtime_official_account.claude_code Runtime_account_access.authorized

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
    (** The client command. {!probe_subscription} and {!run_turn} look for it at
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
val account_file : account -> string option
(** Prefer the legacy [.config.json] in the captured configuration directory
    while it exists. Otherwise directory modes use that directory's
    [.claude.json], and inherited user-HOME mode uses captured HOME/.claude.json.
    Current selections are observed at call time; an invalid one returns [None]. *)
val environment_credential_names : string list
(** The variables {!environment_credential} reads: the cloud provider
    switches, then ANTHROPIC_AUTH_TOKEN, ANTHROPIC_API_KEY and
    CLAUDE_CODE_OAUTH_TOKEN. *)
val environment_credential : account -> string option
(** The first of them that gives a child on this home a credential, in the
    order Claude Code takes them. *)
val runs_on_environment_credential : account -> bool
(** Whether a child on this home is given a credential Claude Code uses before
    its /login account: a cloud provider switch that Claude Code reads as on
    ("1", "true", "yes" or "on"), or a non-empty ANTHROPIC_AUTH_TOKEN,
    ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN. Captured selections inspect
    their private environment; Current selections observe the declaration now. *)

(** One image attached to a turn's user message. [base64_data] is the raw
    base64 payload with no data-URL prefix and no newlines, the shape the
    stream-json image block takes. *)
type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }

(** How a launch meets its session. A caller that names none gets
    [Start_unsaved]: only one that will resume the session leaves a transcript
    in the account home. *)
type session_mode =
  | Start
      (** A new session, which the client saves as a transcript in the
          account home so a later launch can resume it. *)
  | Start_unsaved
      (** A new session that is never resumed. It adds
          [--no-session-persistence], so the client writes no transcript of
          it to the account home: a later [--resume] of its id finds
          nothing. *)
  | Resume of { session_id : string }
      (** The saved session [session_id]. *)

(** What the client does by itself with two notations of a prompt before the
    request: an [@path] attaches the file or the listing of the directory it
    names, as the user of the server process can read it, and a leading
    [/name] runs a command or a skill of the client. {!run_turn} decides it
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

(** A rate-limit window a [rate_limit_event] spoke for: the event's
    [rateLimitType], or [Unnamed_window] when the event named none. Every
    event without a name speaks for the same unnamed window. *)
type rate_limit_window =
  | Named_window of string
  | Unnamed_window

(** Why the client blocked a turn, read once from the turn's rate-limit
    events so that no consumer reads an event's status itself.

    A turn is blocked only when it ended in a rate-limit refusal: the result
    frame reports a 429, or the last rate-limit event of the turn was
    [rejected]. Any other turn ends as its result frame says, even while an
    earlier window is still [rejected]: a success completes and an overflow
    is an overflow.

    A blocked turn reads each window by the last event the turn saw for it.
    - [Quota_spent]: at least one window's last event was [rejected], so
      the account's window is used up. [resets_at] is the latest reset
      among the rejected windows, when all of them are open again, and
      [None] when any window omitted the reset or gave seconds outside
      the supported calendar. [windows] lists every
      rejected window, the unnamed one included, named ones first in name
      order.
    - [Rate_throttled]: the client reported a 429 and no window's last
      event was [rejected]. Nothing states how long it lasts. *)
type quota_block =
  | Quota_spent of
      { resets_at : int option
      ; windows : rate_limit_window list
      }
  | Rate_throttled

val quota_windows_label : rate_limit_window list -> string
(** The windows of a [Quota_spent] as one word for a log or report line:
    each name, [unnamed] for {!Unnamed_window}, joined with [+]. *)

(** Input side of one provider request, read from an assistant frame, in
    the same exclusive wire convention as {!turn_usage}. The frame's
    output_tokens is a streaming snapshot, not the request's final count, so
    it is not carried. *)
type request_input =
  { input_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; reported_cache_creation_input_tokens : int option
  ; reported_cache_read_input_tokens : int option
  }

(** Usage counts read from a CLI frame. The CLI mirrors Anthropic
    Messages semantics: [input_tokens] is the exclusive wire count (tokens
    after the last cache breakpoint); absent cache fields read as 0 in the
    normalized accounting fields while [reported_cache_*] preserve wire field
    presence ([None] when omitted, [Some 0] when explicitly zero). The
    keeper mapping builds the canonical inclusive
    {!Agent_core.Types.api_usage} from these via
    [Backend_anthropic.usage_of_wire_counts]. *)
type turn_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; reported_cache_creation_input_tokens : int option
  ; reported_cache_read_input_tokens : int option
  }

(** Two facts about one client turn that neither stands in for. *)
type observed_usage =
  { latest_request_input : request_input option
        (** Newest root assistant request, deduplicated by message id: the
            context that request occupied. Child tool envelopes carry their
            own model and usage and cannot replace this root observation.
            Not what the turn spent. *)
  ; turn_total : turn_usage option
        (** Result-frame sum over this client turn's provider calls: what
            the turn spent. Not a context window size. *)
  }

type turn_result =
  { session_id : string
  ; turn_id : string
  ; model : string
  ; text : string
  ; dynamic_tool_calls : int
  ; subscription : subscription
  ; resumed : bool
  ; usage : observed_usage
  }

type terminal_boundary_outcome = Runtime_official_client_tool.terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop = Runtime_official_client_tool.host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

type dynamic_tool_result = Runtime_official_client_tool.dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type dynamic_tool = Runtime_official_client_tool.dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : Runtime_official_client_tool.loading
  ; result_bound : Runtime_official_client_tool.result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Agent_core.Tool.effect_contract
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

(** A partial block keeps the SDK message id and block index. A complete-only
    envelope has its own UUID and content ordinal; neither is a turn-wide text
    bucket. This identity is separate from native tool occurrence identity. *)
type content_block =
  | Partial_block of { message_id : string; index : int }
  | Assistant_block of { uuid : string; ordinal : int }

type content_channel = Text_content | Thinking_content

type native_task_status = Runtime_native_tasks.status =
  | Task_pending | Task_running | Task_completed | Task_failed | Task_killed | Task_paused

type native_task_terminal = Runtime_native_tasks.terminal = Task_completed_notice | Task_failed_notice | Task_stopped_notice
type native_task_reason = Runtime_native_tasks.reason = Worker_restart
type native_task_boundary = Runtime_native_tasks.boundary = Task_terminal_unobserved | Task_terminal_observed
(** Whether this run has supplied terminal evidence, not whether it is running.
    A resumed run needs a fresh registration and a newer provider run_id. *)

type native_task_usage = Runtime_native_tasks.usage =
  { total_tokens : int; tool_uses : int; duration_ms : int }
(** Provider task observations, never the root model's usage. [duration_ms]
    preserves the signed safe integer reported by the provider's wall-clock
    subtraction; a negative value neither fails nor terminates the task. *)

type native_task_event = Runtime_native_tasks.event =
  | Task_registered of
      { subagent_type : string option; is_backgrounded : bool option
      ; skip_transcript : bool option; ambient : bool option }
      (** Registration declares no task status. [None] means not reported. *)
  | Task_patched of
      { status : native_task_status option; is_backgrounded : bool option
      ; end_time : int option; total_paused_ms : int option }
      (** [total_paused_ms] retains signed safe integers; absence is
          unreported, not zero. [end_time] admission retains the separate
          nonnegative timestamp check. *)
  | Task_progress_reported of
      { usage : native_task_usage; last_tool_name : string option }
  | Task_terminal_reported of
      { outcome : native_task_terminal; reason : native_task_reason option
      ; usage : native_task_usage option; skip_transcript : bool option
      ; ambient : bool option }

type native_task_owner = private
  { invocation : Runtime_claude_input_attribution.ticket
  ; task_id : string; run_id : string; call_id : string
  ; call_envelope_uuid : string; call_ordinal : int }
(** Exact root Agent occurrence that registered this task run. The call may
    already have returned an async launch result. [run_id] is opaque except
    for the provider-declared lexical ordering of runs of the same task.
    [invocation] is the actual ticket minted before this runtime invocation's
    user write, also emitted by its Prepared input observation. Replayed SDK
    IDs cannot replace this invocation identity. It proves the receiving
    invocation, not the native envelope's consumed-input attribution. *)

type native_task_observation = private
  { owner : native_task_owner; uuid : string; event : native_task_event
  ; boundary : native_task_boundary }
(** Invocation-local observations: explicit session/run identity, Native_full,
    unambiguous Root_response/Built_in Agent and provider root spawn depth.
    No ownership is inferred for run-less, unknown or child task frames.
    Raw prompt, summary, description, error and output-file bodies are excluded.
    [boundary] is the registry's post-event fact. Later terminal notices and
    metadata-only patches preserve it; they cannot reopen a sealed run.
    Task termination does not terminate the native call, model response or turn.
    This client still returns on the first root result; post-result receiving
    requires a separate process/session lifetime implementation. *)

type native_agent_parent_witness = private
  { invocation : Runtime_claude_input_attribution.ticket
  ; call_id : string
  ; call_envelope_uuid : string
  ; call_ordinal : int
  }
(** Invocation-registry witness to an unambiguous Root_response/Built_in Agent
    call admitted under Native_full. An open or returned native call retains
    the same original envelope UUID and its observed content-array ordinal;
    this is not an API streaming index. [invocation] refers to the actual
    immutable Prepared ticket captured once by that runtime's native registry,
    not a copied provider session or a newly generated identifier. No task/run,
    consumed-input attribution or publication authority is inferred. A later
    input join must compare the whole ticket, including receiver generation and
    client UUID, before reading or changing its owner evidence cache.
    Later call-ID reuse can make
    the registry ambiguous and subsequent child observations unknown; an
    earlier witness remains its immutable historical snapshot, not current
    authority or cancellation evidence. It certifies only the original
    native call, not a separately supplied body's authenticity or parent pairing.
    [complete_child_content] retains the actual accepted body/parent together;
    a downstream input join also compares its literal parent with [call_id]. *)

type complete_child_content = private
  { invocation : Runtime_claude_input_attribution.ticket
  ; observation_id : string
  ; parent_tool_use_id : string
  ; parent_occurrence : native_agent_parent_witness option
  ; message_id : string option
  ; model : string
  ; block : content_block
  ; channel : content_channel
  ; text : string
  }
(** Validated complete-frame child model content from the actual runtime
    invocation. Only the producer can construct this record; capturing a genuine
    parent witness cannot attach a different body or literal parent to it.
    [invocation] is the native registry's actual immutable Prepared ticket,
    even when the parent is unknown. [observation_id] is minted once per actual
    accepted complete child model envelope and shared by its body blocks. It is
    distinct across repeated accepted provider envelopes, including an unknown
    observation before its parent and a later known snapshot. It is an opaque
    observation identity, not a delivery/commit receipt or ordering clock.
    This proves observed provider provenance,
    not child consumption of a parent input group or Task/run ownership. *)

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { message_id : string option
      ; block : content_block
      ; text : string
      }
      (** A partial text delta or the missing suffix of a complete [assistant]
          block. [message_id] is the frame's
          [message.id]. The CLI writes each content block of a response as
          its own frame under the same id, so blocks sharing an id are one
          assistant message and a new id is the next one. [None] when the
          frame carries no id. Complete-envelope body isolation admits only
          root model responses here. Partial events rely on the SDK's
          main-session-only contract; their parser checks the session and
          event shape without independently validating parent scope. *)
  | Thinking_delta of
      { message_id : string option
      ; block : content_block
      ; text : string
      }
      (** Provider-exposed thinking text from partial or complete assistant
          blocks. Complete child envelopes use [Child_content_observed];
          partial attribution relies on the SDK main-session-only contract
          described on [Text_delta]. Opaque signatures and redacted payloads
          are not text. *)
  | Child_content_observed of complete_child_content
      (** Provider-exposed text or thinking from a complete child assistant
          envelope, retaining its literal parent call and [Assistant_block]
          UUID/content ordinal. [None] means the envelope has no message id.
          [model] is the child envelope's reported model, never a root model.
          Each accepted envelope reports a body snapshot, including empty
          text. The host observation ID distinguishes actual accepted frames,
          including repeated provider UUIDs; its original ordinal/channel owns
          each body. Redelivery of that observation can be applied idempotently;
          a separate accepted replay is not agreement of changed replay bodies. The
          parent call is provenance, not an inferred task owner.
          [parent_occurrence] is the registry's fact when this body is observed,
          even before task registration or after native return. [None] means
          the parent is unknown, ambiguous, not a root built-in Agent, or not
          admitted under Native_full. It preserves the supplied body and parent
          ID and never retroactively upgrades an earlier unknown observation.
          A later observation is not certification of the earlier binding. Child
          content cannot supply the root reply, root response-emitted evidence,
          model or usage. This is separate from root partial reconciliation.
          Keeper can deliver private content through its separate bound/rejected
          observation callback. Driver sinks, child display and persistence are
          not yet connected. *)
  | Content_block_stopped of { block : content_block; channel : content_channel }
      (** Published once after a partial block's stop and complete-envelope
          reconciliation, in either wire order. A late complete suffix precedes
          this event under the original identity. Complete-only blocks close
          after their content. Empty partial blocks close at their wire stop. *)
  | Dynamic_tool_started of
      { call_id : string
      ; tool_name : string
      ; arguments : Yojson.Safe.t
      }
  | Dynamic_tool_finished of { call_id : string }
  | Native_tool_started of Runtime_native_tools.observation
  | Native_tool_finished of Runtime_native_tools.finished
  | Native_tool_progress of
      { identity : Runtime_native_tools.action_identity
      ; progress : Runtime_native_tools.progress
      }
      (** A UUID-deduplicated root heartbeat or Agent retry notice matched to the literal parent call
          in this invocation. Invalid/unowned observations neither publish a
          tool row nor fail a healthy turn. Agent retry requires Native_full;
          clear matches an earlier notice's opaque progress id and agent type.
          No progress-id prefix is parsed. *)
  | Native_task_observed of native_task_observation
  | Usage_windows_reported of Runtime_provider_usage_window.report
      (** The windows a [rate_limit_event] reported, for the operator
          projection only; nothing that routes or retries reads it. *)
  | Provider_retry_observed of Runtime_claude_api_retry.t
      (** A root API request retry in this exact session. Independent of native
          tool retries, fallback attempts and thinking. Malformed or other-session
          notices are ignored; no private error text is published. *)
  | Conversation_compacted
      (** The client reported a [compact_boundary]: it summarised the
          conversation during this turn, so the copies the session held of
          earlier prompts are no longer there as sent. *)
  | Usage_reported of
      { session_id : string
      ; turn_id : string
      ; model : string
      ; usage : turn_usage
      }
      (** The turn's spend from the result frame of [session_id] ([turn_id]
          is its [uuid]),
          emitted once the frame is known to be this session's and before it
          decides whether the turn succeeded, so a failed turn still reports
          it. Absent when the frame carries no usage or no model response was
          measured. *)
  | Turn_finished of { text : string }

val dynamic_tool_spec : dynamic_tool -> Yojson.Safe.t
(** One [tools/list] entry as the MCP server answers Claude Code
    (code.claude.com/docs/en/mcp). Its [_meta] carries
    ["anthropic/alwaysLoad": true] for an {!Runtime_official_client_tool.Upfront}
    tool, which exempts it from Claude Code's tool search, and
    ["anthropic/maxResultSizeChars": n] for a
    {!Runtime_official_client_tool.Bounded_bytes} [n] tool. A tool with
    neither carries no [_meta]. Its [annotations] carry
    ["readOnlyHint": true] for a tool declared [Always Read_only], which lets
    Claude Code send its calls beside other read-only calls; other tools carry
    no [annotations]. *)

val dynamic_tool_bytes : dynamic_tool list -> int
(** Bytes the tool declarations occupy in the request this process builds: each
    name, description and serialized input schema, plus the serialized
    [annotations] and [_meta] of a tool that carries them. Not provider tokens: it bounds the
    request, it does not price it. *)

(** The cause Claude Code names on an API diagnostic envelope, in the
    [error] member next to [is_api_error_message]. *)
type api_error_cause =
  | Authentication_failed
      (** The client's credential was refused or could not be renewed. The
          result frame of such a turn can carry no HTTP status: measured
          with a login past its time limit. *)
  | Billing_error
      (** The provider refused the account for billing, subscription, or
          credit exhaustion (SDKAssistantMessage.error = ["billing_error"]). *)
  | Oauth_org_not_allowed
      (** The client refused OAuth subscription access for the organization
          (measured on Claude Code 2.1.352: [error = "oauth_org_not_allowed"],
          [api_error_code = "oauth_not_allowed_for_organization"],
          [api_error_status = 403] with subscription ended/past-due guidance;
          not ["billing_error"]). *)
  | Rate_limit
      (** The provider rate-limited the request
          (SDKAssistantMessage.error = ["rate_limit"]). *)
  | Other_api_error_cause  (** Any other value the client sent. *)

(** The reason Claude Code names in [startup_failure_reason] on an
    [error_during_execution] result frame emitted before the session starts.
    Measured on Claude Code 2.1.332 (2026-11-27): on [--resume], startup gates
    run before the CLI adopts the resumed session ID, so that frame carries the
    process's freshly minted UUID rather than the requested resume ID. *)
type startup_failure_reason =
  | Org_config_required_unavailable
      (** Organization policy limits or managed settings could not be loaded
          (network, proxy, or Anthropic error); retrying may succeed. *)
  | Org_config_refused
      (** Anthropic refused organization policy limits or managed settings for
          this sign-in (expired or revoked session, or org denies Claude Code);
          re-authentication or an admin change is needed. *)
  | Other_startup_failure of string
      (** Any other [startup_failure_reason] emitted by the CLI
          (for example [config_file_invalid]). *)

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
      (** The CLI process could not be started; nothing was sent. *)
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Subscription_required of string
  | Unsupported_control_request of string
  | Turn_transport_interrupted of
      { stage : string
      ; tool_effect_attempted : bool
      ; detail : string
      }
  | Context_window_exceeded of
      { message : string
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Turn_failed of string
  | Turn_failed_with_observation of
      { detail : string
      ; api_error_status : int option
        (** The result frame's structured HTTP status, when present. Keep it
            separate from the diagnostic so callers can distinguish account
            access from a generic provider rejection without reading prose. *)
      ; api_error_cause : api_error_cause option
        (** The cause named by the root response's API diagnostic envelope
            that ended the turn; [None] when no such envelope ended it or the
            envelope named none. *)
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Startup_refused of
      { reason : startup_failure_reason
      ; api_error_status : int option
        (** Structured HTTP status on the startup refusal frame, when present. *)
      ; detail : string
      }
      (** The CLI refused to open the session before initialize completed and
          named [startup_failure_reason] on its result frame. No turn input
          was sent, no tool ran, and no response was emitted. *)
  | Stopped_by_host of
      { stop : host_stop
      ; latest_request_input : request_input option
        (** Input side of the newest assistant request seen before the host
            ended the turn. The result frame never arrives after a host
            stop, so the turn's spend is not observed; the assistant
            frames' output counts are streaming snapshots and do not
            replace it. *)
      }
  | Quota_blocked of
      { api_error_status : int option
      ; block : quota_block
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Process_exited of
      { detail : string
      ; turn_admitted : bool
      }
      (** [turn_admitted] is false when the client died before the turn was
          admitted, which means no turn was submitted and another candidate may
          still be tried. *)
  | Unhandled_exception of string
      (** An exception nothing in the runtime expected, caught as the turn
          leaves it: a host-side failure such as a refused process signal,
          not something the client sent. The string is the exception. That
          catch-all re-raises [Out_of_memory], [Stack_overflow] and
          [Sys.Break] instead. *)
  | Timeout of Runtime_timeout_payload.t

val error_to_string : error -> string

val login_environment : account_home:string -> (string array, error) result
(** The environment of the login CLI on [account_home], which the login
    creates the account in. It starts no CLI itself, and no turn or probe runs
    on it: those take an {!authorized_account}. *)

val validate_turn_inputs :
  dynamic_tools:dynamic_tool list ->
  images:image_input list ->
  (unit, error) result
(** Check the tool names and images before a login probe, even when the
    caller defers composing its prompt until the account is admitted. *)

val validate_prompt :
  config -> session_mode:session_mode -> prompt:string -> (unit, error) result
(** Check the process settings, session and composed prompt. {!validate_turn}
    combines this check with {!validate_turn_inputs}. *)

val validate_turn :
  ?dynamic_tools:dynamic_tool list ->
  ?session_mode:session_mode ->
  config ->
  prompt:string ->
  images:image_input list ->
  (unit, error) result

val probe_subscription :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:authorized_account ->
  config ->
  (subscription, error) result
(** Measure the official CLI login without submitting a model turn. The child
    receives the same credential-preserving allowlisted environment as [run_turn].
    Its stdout is a private file in the temporary directory, which [cwd]'s
    directory capability opens: one built from [Eio.Stdenv.fs] reaches it.
    [run_turn] probes the same way when it is not given a subscription. *)

(** What {!purge_project} did with the copy Claude Code keeps of a project. *)
type project_purge =
  | Project_purged  (** [claude purge --yes] exited 0. *)
  | Project_not_purged of string
      (** The CLI was not asked, or did not exit 0: it is older than
          2.1.288, the first to name [claude purge], its version could not be
          read, it did not end within the bound, or it did not start. A CLI
          that holds no state of the project exits 1 as well (2.1.322), so
          this does not say that a copy is there. The detail can name a path
          of the server. *)

val purge_project :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:authorized_account ->
  cli_path:string ->
  timeout_s:float ->
  project:string ->
  project_purge
(** Deletes what Claude Code keeps of [project] in the home of [account]: its
    transcripts, tasks, file history and its entry in [.claude.json]
    ({{:https://code.claude.com/docs/en/cli-reference} claude purge}). Old
    copies of [.claude.json] under [backups/] can keep the entry until they
    rotate out. [project] is the real path the turns of the project started
    in. [cli_path] is the client command, looked for as a turn does. It asks [claude --version] first, and starts [claude purge --yes]
    only on 2.1.288 or later, with the environment of a turn and no settings
    layer. [timeout_s] bounds the two together. [cwd] is where the CLI starts
    and the directory capability its stdout file is opened through, as for
    {!probe_subscription}. *)

val cli_admitted_reasoning_effort :
  Llm_provider.Reasoning_effort.t -> Llm_provider.Reasoning_effort.t
(** Admit the canonical effort to Claude Code's CLI vocabulary: [Minimal]
    becomes [Low] and [Ultra] becomes [Max]. Other declared values stay exact.
    [command] rejects either unsupported value if a caller skips admission. *)

val takes_effort : Llm_provider.Reasoning_effort.t -> bool
(** Whether the client has a flag for the effort. The model behind it may take
    less. *)

val with_system_prompt_file : string option -> (string option -> 'a) -> 'a
(** [with_system_prompt_file (Some contents) use] writes [contents] to a new
    file only its owner can read, calls [use] with the file's absolute path,
    and removes the file when [use] returns, raises or is cancelled. [None]
    makes no file. Exposed so a test can hold what stays on disk. *)

val command :
  system_prompt_file:string option ->
  prompt_notations:prompt_notations ->
  config ->
  dynamic_tools:dynamic_tool list ->
  reasoning_effort:Llm_provider.Reasoning_effort.t option ->
  session_mode:session_mode ->
  session_id:string ->
  (string list, error) result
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

val run_turn :
  ?on_protocol_result:((turn_result, error) result -> unit) ->
  (* Called at most once, when the protocol returns a typed result,
     before closing stdin and reaping the child. Local admission and
     exceptions can bypass this callback. Cleanup can still interrupt
     the call. This observer runs synchronously. *)
  ?dynamic_tools:dynamic_tool list ->
  ?reasoning_effort:Llm_provider.Reasoning_effort.t ->
  ?session_mode:session_mode ->
  ?admitted_subscription:subscription ->
  ?on_spawned:(unit -> unit) ->
  ?on_prompt_sent:(unit -> unit) ->
  (* Called after the complete turn-input message is written to the CLI.
      This is transport evidence, not provider acceptance. Never called for
      preparation, spawn, handshake, or incomplete input-write failures. *)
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
  ?on_stream_event:(stream_event -> unit) ->
  (* An exception it raises, other than a cancellation or an operator
     interrupt, is logged and the turn goes on. *)
  ?on_input_observation:(Runtime_claude_input_attribution.observation -> unit) ->
  (* Optional invocation-local ticket/write/response metadata, separate from
     authored content and native tasks. It does not extend receiver lifetime. *)
  account:authorized_account ->
  config ->
  prompt:string ->
  images:image_input list ->
  (turn_result, error) result
(** Execute one turn through Claude Code's stream-json control protocol.

    Supported API-key, token and routing environment variables are preserved.
    Preflight uses the same settings isolation as the turn; credential validity
    and selected-model access are established by the actual turn.

    The client reads the notations of [prompt] itself, whatever
    [config.native] grants ({!prompt_notations}). A [Native_none] turn starts
    the client with [@path] mentions off, so the model gets the path, not the
    file or the listing. On an account where
    {!Runtime_account_access.authorize_native_for_account} refuses
    [Native_read], the commands of the client are off too. *)

(** Whether a status a child of [account] reported says the provider refused
    the API key of the account (RFC
    a-persons-api-key-is-their-own-provider-account 3.5): HTTP 401, on an
    account that runs on a key of a file
    ({!Runtime_official_account.key_file}), whose child has that key as its
    one credential. [api_error_status] is the status of a terminal result
    ({!error}) or of a retry the client reported. The status is read as a
    value, and no sentence of the provider is read. On an account of a login
    it is [false] for every status. *)
val key_refused : authorized_account -> api_error_status:int option -> bool
