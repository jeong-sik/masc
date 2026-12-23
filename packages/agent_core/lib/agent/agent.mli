(** Agent: structured concurrency agent with hooks, tools, and handoffs.

    {b type t is abstract.}  Use accessor functions below to inspect
    agent state.  Direct record field access is restricted to
    library-internal code via [Agent_types.t].

    @stability Stable
    @since 0.93.1 *)

(** {1 Types (re-exported from Agent_types)} *)

type periodic_callback = Agent_types.periodic_callback =
  { interval_sec : float
  ; callback : unit -> unit
  }

type checkpoint_stage = Agent_types.checkpoint_stage =
  | After_input_wait_changed
  | After_assistant_collected
  | After_tool_results_appended
  | After_context_injection
  | After_rejected_response_dropped
  (** Written by the caller, not the pipeline: the checkpoint that stood after
      the assistant's response was collected, with that response removed
      because accept refused it. Same turn count as the one it replaces. *)

val checkpoint_stage_to_string : checkpoint_stage -> string

type checkpoint_snapshot = Agent_types.checkpoint_snapshot =
  { stage : checkpoint_stage
  ; turn : int
  ; checkpoint : Checkpoint.t
  ; timestamp : float
  }

type checkpoint_sink = Agent_types.checkpoint_sink
(** Input-wait changes hold the Agent state lock through this callback and
    install their candidate only after [Ok ()]. Do not re-enter the same
    Agent's checkpoint or mutating APIs. Without a caller sink, a running
    journal covers its own input transitions. A reply outside the owning
    invocation is in-memory only.
    A callback reporting an uncertain write must preserve that uncertainty;
    [Error] does not prove its external storage was untouched. *)

(** Agent-level provider-fit policy. [Body_only] requires exact serialized-byte
    admission and also requires token measurement whenever a serving constraint
    is declared. [Require_exact_fit] additionally requires provider-native
    measurement and a declared context limit for every call; unsupported or
    incomplete evidence fails closed. Token counts are never estimated. *)
type context_fit_admission = Agent_types.context_fit_admission =
  | Body_only
  | Require_exact_fit

type narrower_model_input = Agent_types.narrower_model_input

type model_input_candidates = Agent_types.model_input_candidates =
  { request : Llm_provider.Types.message list
  ; narrower : narrower_model_input list
  }

type model_input_projection = Agent_types.model_input_projection

(** The candidates of a projection that names no narrower request. *)
val one_request : Llm_provider.Types.message list -> model_input_candidates

type pre_dispatch_serialization_observer = Agent_types.pre_dispatch_serialization_observer

type serialization_executor = Agent_types.serialization_executor = { run : 'a. (unit -> 'a) -> 'a }

type options = Agent_types.options =
  { provider_config : Llm_provider.Provider_config.t option
  ; deferred_tools : Tool.t list
    (** Deferrable schemas. Eager tools stay outside this list; reference-based
        admission does not widen this catalog. Adding this field is a breaking
        change for direct [options] constructors. *)
  ; reasoning_source_change : Llm_provider.Reasoning_history_projection.source_change_policy
    (** Defaults to [Reject_incompatible]. [Exclude_unselected] admits a
        provider/model change without deleting canonical reasoning. Resume is
        provisional; dispatch requires each foreign artifact to be outside the
        target's replay obligation
        ([Llm_provider.Reasoning_replay_contract.replay_obligation]). One
        inside it is refused before dispatch as
        [Api (InvalidRequest { reason = Attempt_rejected })]. *)
  ; stream_idle_timeout_s : float option
  ; first_event_timeout_s : float option
  ; body_timeout_s : float option
  ; call_timeout_s : float option
  ; admission_timeout_s : float option
  ; permit_wait : Llm_provider.Provider_admission.permit_wait Atomic.t option
  ; hooks : Hooks.hooks
  ; tracer : Tracing.t
  ; trace_link : (string * string) option
  ; raw_trace : Raw_trace.t option
  ; context_injector : Hooks.context_injector option
  ; event_bus : Event_bus.t option
  ; elicitation : Hooks.elicitation_callback option
  ; tool_approval : Hooks.tool_approval_callback option
    (** Closed synchronous exact-tool approval callback. *)
  ; description : string option
  ; periodic_callbacks : periodic_callback list
  ; on_run_complete : (bool -> unit) option
  ; transport : Llm_provider.Llm_transport.t option
  }

type lifecycle_status = Agent_lifecycle.lifecycle_status =
  | Accepted
  | Ready
  | Running
  | Completed
  | Failed

type lifecycle_snapshot = Agent_lifecycle.lifecycle_snapshot

(** A mutable continuation admits one active public run at a time, including
    single-turn and streaming calls. An overlapping call returns
    [Config (InvalidConfig _)] without replacing the owner's snapshot. *)
type t

(** {1 Accessors} *)

val state : t -> Types.agent_state
val lifecycle : t -> lifecycle_snapshot option
val pending_input : t -> Agent_input_request.pending option
(** Current owned input wait. [None] means no outstanding request on this Agent
    continuation. Preserved by checkpoint/resume; not inferred from events. *)
val tools : t -> Tool_set.t
val eager_tools : t -> Tool_set.t
(** Tools admitted independently of request-history references. *)

val extend_tools : ?order:string list -> t -> Tool.t list -> unit
(** Widen the callable tool set mid-turn. A deferred tool surface hands the
    model an index and supplies a schema only when it is asked for, so the set
    the agent can call is not known when the turn starts.

    Without [order] the added tools go at the end. With it, each added tool
    whose name [order] ranks goes right after the last held tool ranked before
    it (or right before the first ranked after it), so a set widened one tool
    at a time comes out in the order a caller composing the whole set in
    [order] would send. A provider that caches the tool array as a request
    prefix then sees the next turn's array unchanged. Held tools never move;
    a name [order] does not rank goes at the end.

    Widening only. Removing a tool mid-turn would leave a [tool_use] the model
    already emitted to be dropped by the admission index rather than answered,
    and a name that was callable stays callable under widening. A name the
    agent already holds is ignored, so a tool cannot be rebound to a different
    closure while the turn that may have called it is still running. *)

val context : t -> Context.t
val options : t -> options
val provider_config : t -> Llm_provider.Provider_config.t option
val media_store : t -> History.media_store
val net : t -> [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
val description : t -> string option

(** {1 Defaults} *)

val default_options : options
val agent_core_version : string

(** {1 Construction} *)

(** [checkpoint_sink] selects caller-owned checkpoint persistence. Its failure
    rejects the candidate mutation or continuation, including during journalled
    execution; existing sinks may perform Owner and input authority transitions.
    These checkpoints are not also appended to the execution journal. Without
    a caller sink, journalled execution commits frozen typed checkpoint facts;
    without either store, state remains in memory. The journal reader reports
    absence explicitly and does not fall back to caller-owned checkpoints.

    [options.provider_config] is the exact typed provider carrier. Endpoint,
    credential, request path, headers, and capability overrides are preserved.

    [context_fit_admission], [model_input_projection], and
    [pre_dispatch_serialization_observer] are separate from [options] so callers
    that construct options records remain source-compatible.
    The optional projection is applied once during turn preparation; native
    request measurement and provider dispatch consume the same projected
    messages. A returned [Error detail] or non-reserved callback exception
    fails the turn as {!Error.HookExecutionFailed}.

    [pre_dispatch_serialization_observer] receives metadata-only evidence for
    the admitted provider body before built-in HTTP dispatch is attempted. It
    does not prove that transport dispatch started or completed.

    [serialization_executor] runs the serialisation of each admitted provider
    body, which walks every message in the request. Supply one that runs on
    another domain to keep the caller's scheduler free of that walk.

    [media_store] holds the bytes of the media in this agent's history: tool
    result media is put there when the result enters history, and requests
    read it back. It has no default, because a store that does not outlive
    the process leaves a restored history naming bytes nobody holds. *)
val create
  :  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> media_store:History.media_store
  -> config:Types.agent_config
  -> ?tools:Tool.t list
  -> ?context:Context.t
  -> ?options:options
  -> ?context_fit_admission:context_fit_admission
  -> ?model_input_projection:model_input_projection
  -> ?pre_dispatch_serialization_observer:pre_dispatch_serialization_observer
  -> ?serialization_executor:serialization_executor
  -> ?checkpoint_sink:checkpoint_sink
  -> unit
  -> t

(** Copy the conversation, including any pending input. The clone starts
    without a lifecycle or worker trace. During an input checkpoint write,
    a clone sees the messages and pending input from before the write.
    This also applies to callers on other fibers. The caller coordinates
    any shared checkpoint sink. *)
val clone : ?copy_context:bool -> t -> t

(** {1 Agent Card} *)

(** Build a discovery card with the exact caller-owned interface authority.
    The authority is mandatory and non-empty; AGENT_CORE never invents an endpoint,
    protocol binding, or protocol version. *)
val card
  :  supported_interfaces:Agent_card.supported_interfaces
  -> t
  -> Agent_card.agent_card

(** {1 Execution} *)

include module type of Pipeline_common.Strategy

(** Additive provider-failure carrier.  Existing execution entry points are
    exact projections of this record's [error] field. *)
type detailed_error = Provider_failure_attribution.detailed_error =
  { error : Error.t
  ; provider_failure : Provider_failure_attribution.t option
  }

(** Application-lifetime CPU capability shared by execution journals. *)
type execution_runtime

(** One caller-owned directory for one fresh Agent API-call execution scope. *)
type execution_store

(** Opaque durable identity for one Agent API-call execution scope. *)
type execution_locator

(** The host's account of who last wrote a still-running scope it reopens. *)
type execution_resume =
  | Resume_writer_exit_unproven of execution_locator
      (** The host does not claim that the process which last wrote the run
          has exited. Code that its Tool handlers started may still be
          running. *)
  | Resume_after_writer_exit of execution_locator
      (** The process that last wrote the run has exited, so no code in that
          process can still write the run. Child processes its Tool handlers
          spawned may outlive it; the settled result says the effect is
          unknown either way. The host must not pass this for a run whose
          writer may still be this process. *)

type execution_terminal_outcome =
  | Terminal_succeeded
  | Terminal_failed
  | Terminal_cancelled

type execution_operator_repair_reason = Effect_outcome_unknown

type execution_recovery_action =
  | Retire
  | Operator_repair_required of execution_operator_repair_reason

type execution_terminal_disposition =
  { outcome : execution_terminal_outcome
  ; recovery : execution_recovery_action
  }

type execution_terminal_evidence =
  { disposition : execution_terminal_disposition
  ; has_tool_attempts : bool
  ; settled_tool_results : Llm_provider.Types.content_block list
    (** As the execution journal records them, before history conversion. *)
  }

type execution_observation =
  | Execution_awaiting
  | Execution_owner_lost of execution_recovery_action
  | Execution_terminal of execution_terminal_evidence

val execution_locator_to_yojson : execution_locator -> Yojson.Safe.t

(** Decode the exact versioned locator emitted by
    {!execution_locator_to_yojson}. Unknown versions or fields are rejected. *)
val execution_locator_of_yojson : Yojson.Safe.t -> (execution_locator, string) result

val create_execution_runtime
  :  sw:Eio.Switch.t
  -> domain_mgr:_ Eio.Domain_manager.t
  -> domain_count:int
  -> (execution_runtime, Error.t) result

(** Lossless read-only projection of AGENT_CORE's canonical recursive execution
    journal. These values are observations only: they cannot append, admit,
    pause, cancel, or terminate execution. *)
module Execution_projection : Agent_execution_projection_intf.S

(** Open the same read-only projection for a currently running scope or after
    process restart. [locator] must identify the top-level run in exactly this
    directory. The call takes no writer lock and performs no recovery writes.
    The returned value is safe to share between fibers; sharing also preserves
    its incremental validated-prefix cache across consumers. Canonical store
    formats predating the actor-lifetime lease protocol are typed unsupported
    storage errors, including their terminal histories. No migration, deletion
    or automatic recovery of those older bytes is performed. *)
val open_execution_projection
  :  runtime:execution_runtime
  -> dir:Eio.Fs.dir_ty Eio.Path.t
  -> execution_locator
  -> (Execution_projection.t, Execution_projection.error) result

val read_execution_terminal :
  Execution_projection.t ->
  (execution_terminal_evidence option, Execution_projection.error) result
(** Read the canonical terminal/recovery disposition after restart, including
    a crash after journal commit but before the host's terminal callback.
    [None] means no root terminal has been observed; liveness is unknown.
    Uses the same recovery derivation
    as terminal settlement, with no writer lock or recovery mutation. A
    terminal disposition alone does not reconstruct the lost Agent response
    or acknowledge its delivery to the host. The evidence includes canonical
    Tool-attempt admission and settled ToolResults for this root Agent run.
    A host can distinguish a
    provider-only failure from effects settled before its checkpoint sink.
    Child results are represented by their enclosing root ToolResult. *)

val observe_execution :
  Execution_projection.t ->
  (execution_observation, Execution_projection.error) result
(** Observe the same canonical terminal evidence, or distinguish an awaiting
    writer from confirmed writer loss. Owner loss requires the existing
    canonical-path claim and OS writer lock plus a fresh validated snapshot
    under that lock. Missing files, identity changes and cleanup failures are
    errors, never owner-loss evidence. The operation creates no lock file and
    performs no recovery writes, replay or execution admission. A lost owner
    carries the recovery action read from the tree its writer last committed,
    derived as terminal settlement derives it:
    [Operator_repair_required] when a Tool attempt was admitted and has no
    settled result, so its external effect is unknown; [Retire] when every
    admitted Tool attempt is settled. [Retire] says nothing about a provider
    request that was open when the writer was lost: what a lost run means for
    the host's own work is the host's decision.
    [Execution_awaiting] includes a competing observation or writer
    admission whose absence has not been established. *)

type uncollected_turn_retirement =
  | Not_uncollected
      (** The run is not a turn cut before its provider response was
          collected. Nothing was written. *)
  | Retired of execution_terminal_evidence
      (** This call closed the open provider attempt, its turn and the root
          [Cancelled]. The evidence is read back from the closed journal. *)

type uncollected_turn_error

val uncollected_turn_error_to_string : uncollected_turn_error -> string

val retire_uncollected_turn
  :  runtime:execution_runtime
  -> dir:Eio.Fs.dir_ty Eio.Path.t
  -> execution_locator
  -> agent_name:string
  -> checkpoint_turn_count:int
  -> (uncollected_turn_retirement, uncollected_turn_error) result
(** Close a run whose writer has exited while one provider attempt is open
    and before the host collected its response. The host calls this when it
    next prepares that run's work, not while it settles the restart. A run
    allows one provider attempt per turn, so the same run cannot continue that
    turn. The host continues the work from the checkpoint it saved before the
    call.

    [checkpoint_turn_count] is the turn count of the newest checkpoint the host
    saved for this run. The run is [Retired] when its single open turn has
    that ordinal, the turn's provider attempt is open, and the attempt has no
    Tool invocation. A recorded response does not change this: without the
    host's collected checkpoint, the run cannot continue the turn either.
    Every other shape is [Not_uncollected], including a finished root and a
    topology that {!run} would refuse on resume.

    The writer lock is taken without waiting. A live writer is an error, and
    the tree is read again under the lock before the abort. A failed writer
    close can follow a committed abort; the host then reads the terminal with
    {!read_execution_terminal} before it decides. Cancellation and reserved
    exceptions are re-raised. *)

(** Configure one durable execution scope. Without [resume], the directory must
    be new and the call starts a fresh scope. With [resume], the same Agent API
    reopens that scope in the same directory, validates Agent identity and the
    restored user input, and replays settled ToolResults without rerunning tool
    gates, handlers, or completion observers. With [Resume_writer_exit_unproven],
    an admitted Tool attempt without a settled result fails closed because its
    external outcome is unknown. With [Resume_after_writer_exit], an open
    attempt of an open invocation of a Tool that continues the turn is settled
    instead: the attempt and the child runs under it close [Cancelled], the
    invocation gets a failed ToolResult of kind [Writer_exited_tool_error]
    saying that the call was cut off, that its effect is unknown and that it
    was not run again, and the next provider request carries that result. The
    handler, its gate and its observers do not run. The settled attempt does
    not make the terminal recovery [Operator_repair_required]. A terminal Tool's
    open attempt, an invocation closed without a result, and an open attempt
    with a descendant Tool invocation that has an attempt but no result still
    fail closed. This includes a descendant already closed by a child abort;
    descendant invocations with recorded results remain valid.
    If a terminal response and its collected checkpoint were persisted before
    the provider/turn close, recovery validates their exact content and turn
    identity, then runs the pending output stage before closing and returning
    that response without another provider call or AfterTurn. The stop reason
    and OnStop decision are validated as for a fresh response. OnStop may repeat
    if interrupted before provider close, so the callback must tolerate replay.
    A successfully closed provider reuses its output decision without calling
    OnStop again. A mismatched terminal checkpoint or a persisted tool invocation
    refuses that terminal recovery.

    The same optional value is accepted by regular, streaming, handoff,
    single-turn, and [Advanced] run entry points; no parallel durable run
    surface is introduced. One store and directory must be used for exactly one
    API call. A cooperative [Yielded] return is a successful terminal boundary
    for that call.

    A run appending a user message binds its exact history position and
    fingerprint to the execution locator. Restore the matching checkpoint
    before resume. [first_message] is how many messages of the history come
    before the agent's first one, 0 when it holds the whole history. The
    position counts from the history's start, so a run that began on the end
    of its history can be resumed on all of it. A missing or different
    message, a scope-only locator supplied to a prompted run, or a different
    prompt yields [Config (InvalidConfig _)] before opening the journal. A turn
    driver supplying no prompt still verifies any binding on the locator.

    [on_scope_ready], when supplied, must persist the opaque locator before
    provider or Tool effects begin. It is invoked for both fresh and resumed
    scopes, so the sink should be idempotent. Failure aborts the scope and the
    Agent call. The same locator and directory can be passed to
    {!open_execution_projection} immediately for live reads or later after a
    restart; the callback is not a separate event or catch-up authority.

    [on_terminal_disposition] is invoked after the terminal journal commit and
    successful writer drain, before this Agent call returns. [Retire] means the
    caller-owned recovery locator may be removed.
    [Operator_repair_required Effect_outcome_unknown] means an admitted Tool
    attempt has no settled result, so automatic retry could duplicate an
    external effect. The sink should persist the decision idempotently. A
    returned error or non-reserved exception fails the Agent call with
    [Error.Internal] after the terminal commit; the recovery locator must
    remain. If writer drain fails, the sink is not invoked and the locator must
    likewise remain. Caller cancellation still reaches the provider and tools;
    the writer is protected through terminal settlement, writer drain, and
    callback before that cancellation is re-raised. If callback cleanup
    also fails, cancellation remains the primary exception and the cleanup
    failure is logged.

    [host_stop] names the exceptions with which the host stops this call so
    that a later process continues it. It is asked only about a reason itself:
    [Eio.Cancel.Cancelled], [Fun.Finally_raised] and [Eio.Exn.Multiple] are
    unwrapped here, and a wrapped reason is a host stop only when every reason
    inside it is one. When the exception that ends the call is a host stop,
    the journal is not closed. The root, its open turn, provider attempt and
    Tool attempt stay open as a process death leaves them,
    [on_terminal_disposition] is not invoked, and the writer closes without a
    terminal. The exception is re-raised. Every other exception closes the
    scope as described above. A nested Agent call started from a Tool runs in
    a child scope of this journal and closes as it does without [host_stop].
    [host_stop] must not raise. *)
val execution_store
  :  runtime:execution_runtime
  -> dir:Eio.Fs.dir_ty Eio.Path.t
  -> ?on_scope_ready:(execution_locator -> (unit, string) result)
  -> ?on_terminal_disposition:(execution_terminal_disposition -> (unit, string) result)
  -> ?host_stop:(exn -> bool)
  -> ?first_message:int
  -> ?resume:execution_resume
  -> unit
  -> execution_store

(** Advanced host-driven execution.  The regular {!run}, {!run_blocks}, and
    streaming entry points remain the simple run-to-completion API. *)
module Advanced : sig
  (** Run-local failover. [next_provider] must authorize the fixed messages
      and tool catalog for the alternate binding, including replay and data
      policy. [on_model_retry_attempt] runs once after the alternate attempt
      opens and before provider I/O, even if the request later fails.
      [select_provider] retains the successful binding for
      [active_provider] to return for subsequent rounds of this execution. *)
  type model_retry_failover =
    { active_provider : unit -> Llm_provider.Provider_config.t option
    ; next_provider : current:Llm_provider.Provider_config.t ->
        messages:Llm_provider.Types.message list -> tool_names:string list ->
        Llm_provider.Provider_config.t option
    ; select_provider : Llm_provider.Provider_config.t -> unit
    }

  type tool_boundary =
    { turn : int
    ; checkpoint_stage : checkpoint_stage
    }

  type boundary_decision =
    | Continue
    | Yield

  type yielded =
    { turn : int
    ; provider_turn_ordinal : int
        (** The exact zero-based pipeline frontier that produced this outcome,
            including a durable replay. [turn] retains its turn-count meaning. *)
    ; checkpoint_stage : checkpoint_stage
    ; checkpoint : Checkpoint.t
    }

  type terminal_tool_completed =
    { turn : int
    ; provider_turn_ordinal : int
    ; receipt : Terminal_tool_receipt.t
    ; checkpoint : Checkpoint.t
    }

  type completed =
    { response : Types.api_response
    ; provider_turn_ordinal : int
        (** The provider turn named by the resolved pipeline frontier. A
            persisted terminal replay returns its original ordinal without
            requiring a new provider response or AfterTurn hook. *)
    }

  type run_outcome =
    | Completed of completed
    | Yielded of yielded
    | Terminal_tool_completed of terminal_tool_completed

  (** Run from one caller-authored input until terminal completion or until
      [on_tool_boundary] requests a cooperative yield.

      The callback is evaluated only after all tool executions for the turn,
      optional context injection, and the final configured checkpoint-sink
      call have succeeded.  [checkpoint_stage] identifies that typed boundary.
      When no checkpoint sink is configured, crossing the stage is an in-memory
      boundary and does not claim durable persistence.

      The callback runs synchronously on the agent fiber and should only inspect
      host state and return a decision; blocking work belongs after a [Yielded]
      return.

      [on_yield] and [on_resume] preserve the regular run API's provider-lease
      callbacks and must be supplied together or both omitted.  When
      [agent_config.yield_on_tool] is enabled, [on_yield] runs after assistant
      collection and its checkpoint have succeeded but before tool execution.
      [on_tool_boundary] remains after tool execution, optional context
      injection, and the final checkpoint sink. [Continue] invokes [on_resume]
      before the next provider turn; [Yield] returns with the lease released
      and does not invoke [on_resume] in this call.

      [Yielded] is a successful host outcome: it is not an agent-core error, does not
      consume or enforce a turn/time/cost budget, and leaves the agent lifecycle
      [Ready].  Its [checkpoint] is captured only after the callback chooses
      [Yield], avoiding checkpoint-copy overhead on [Continue]. *)
  val run_blocks_detailed
    :  sw:Eio.Switch.t
    -> ?clock:_ Eio.Time.clock
    -> ?on_yield:(unit -> unit)
    -> ?on_resume:(unit -> unit)
    -> ?execution_store:execution_store
    -> ?input_metadata:Types.metadata
    -> ?allow_model_retry:(turn:int -> bool)
    -> ?model_retry_failover:model_retry_failover
    -> ?on_model_retry_attempt:(unit -> unit)
    -> api_strategy:api_strategy
    -> on_tool_boundary:(tool_boundary -> boundary_decision)
    -> t
    -> Types.content_block list
    -> (run_outcome, detailed_error) result

  (** Exact error projection of {!run_blocks_detailed}. *)
  val run_blocks
    :  sw:Eio.Switch.t
    -> ?clock:_ Eio.Time.clock
    -> ?on_yield:(unit -> unit)
    -> ?on_resume:(unit -> unit)
    -> ?execution_store:execution_store
    -> ?input_metadata:Types.metadata
    -> ?allow_model_retry:(turn:int -> bool)
    -> ?model_retry_failover:model_retry_failover
    -> ?on_model_retry_attempt:(unit -> unit)
    -> api_strategy:api_strategy
    -> on_tool_boundary:(tool_boundary -> boundary_decision)
    -> t
    -> Types.content_block list
    -> (run_outcome, Error.t) result

  (** Continue an already-populated agent conversation without appending a new
      caller-authored input. This is the typed post-checkpoint continuation
      boundary for a host that needs to re-shape the next provider turn (for
      example, disabling thinking after a [MaxTokens] truncation) while
      preserving tool results already recorded in the checkpoint.

      Lifecycle events, raw tracing, provider-lease callbacks, periodic
      callbacks, and cooperative tool-boundary yields are identical to
      {!run_blocks_detailed}. The caller must restore or otherwise populate
      the agent state before calling this function. *)
  val continue_detailed
    :  sw:Eio.Switch.t
    -> ?clock:_ Eio.Time.clock
    -> ?on_yield:(unit -> unit)
    -> ?on_resume:(unit -> unit)
    -> ?execution_store:execution_store
    -> api_strategy:api_strategy
    -> on_tool_boundary:(tool_boundary -> boundary_decision)
    -> t
    -> (run_outcome, detailed_error) result

  (** Exact error projection of {!continue_detailed}. *)
  val continue
    :  sw:Eio.Switch.t
    -> ?clock:_ Eio.Time.clock
    -> ?on_yield:(unit -> unit)
    -> ?on_resume:(unit -> unit)
    -> ?execution_store:execution_store
    -> api_strategy:api_strategy
    -> on_tool_boundary:(tool_boundary -> boundary_decision)
    -> t
    -> (run_outcome, Error.t) result
end

(** Detailed counterpart of {!run}. *)
val run_detailed
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> t
  -> string
  -> (Types.api_response, detailed_error) result

(** Run the agent until a provider returns a terminal response or a typed error.
    The tool loop is unbounded: AGENT_CORE does not stop it because of turn count,
    idle-turn count, tool-round count, accumulated cost, or token usage. Those
    values are observations only.

    The caller owns the lifetime of the run through Eio structured
    concurrency. Use a caller-owned child switch or cancellation scope to stop
    one run without cancelling unrelated lanes, and wrap that scope in an
    objective deadline when a whole-run timeout is required. Supplying [clock]
    does not create such a deadline; it supplies time to periodic callbacks and
    to explicitly configured provider body or stream-idle timeouts.
    Caller-initiated [Eio.Cancel.Cancelled] propagates and is not converted into
    an agent result.

    [on_yield] is called after a non-empty tool batch and the collected
    assistant checkpoint have been validated, immediately before the first
    tool hook or implementation starts. [on_resume] is called before the next
    LLM turn, allowing callers to release/re-acquire provider capacity. They
    must be supplied together or both omitted and are invoked only when
    [agent_config.yield_on_tool = true].
    @since 0.100.0 *)
val run
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> t
  -> string
  -> (Types.api_response, Error.t) result

(** Run agent to completion with a user-authored content block list.
    This is the multimodal entrypoint for callers that need to pass text
    together with images, documents, or audio. Text blocks are UTF-8 sanitized;
    non-text media payloads are preserved.

    [input_metadata] (default empty) becomes the metadata of the User message
    this call appends, stamped when the message is created. A key may appear
    once. It is not applied when an [execution_store] resumes the run: the
    restored message already carries what was stamped at its creation. *)
val run_blocks
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> ?input_metadata:Types.metadata
  -> t
  -> Types.content_block list
  -> (Types.api_response, Error.t) result

(** Detailed counterpart of {!run_blocks}. *)
val run_blocks_detailed
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> ?input_metadata:Types.metadata
  -> t
  -> Types.content_block list
  -> (Types.api_response, detailed_error) result

(** Stream a full agent run. A model explicitly declaring no native streaming
    uses sync dispatch and publishes completed-response events before tool-name
    admission; those events do not represent incremental provider delivery.
    Non-fatal exceptions raised by [on_event] are logged and do not abort the run. *)
val run_stream
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> on_event:(Types.sse_event -> unit)
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> t
  -> string
  -> (Types.api_response, Error.t) result

(** Detailed counterpart of {!run_stream}. *)
val run_stream_detailed
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> on_event:(Types.sse_event -> unit)
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> t
  -> string
  -> (Types.api_response, detailed_error) result

(** Stream a full agent run with a user-authored content block list.
    See {!run_blocks}. *)
val run_stream_blocks
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> on_event:(Types.sse_event -> unit)
  -> ?on_yield:(unit -> unit)
  -> ?on_resume:(unit -> unit)
  -> ?execution_store:execution_store
  -> ?input_metadata:Types.metadata
  -> t
  -> Types.content_block list
  -> (Types.api_response, Error.t) result

(** Stream one agent turn. Non-fatal exceptions raised by [on_event] are
    logged and do not abort the turn. A response or terminal tool leaves
    [Completed], ordinary tool work leaves [Ready] and a failure leaves
    [Failed]. This call opens no raw trace and has no full-run callback. *)
val run_turn_stream
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> on_event:(Types.sse_event -> unit)
  -> ?on_telemetry:(Llm_provider.Telemetry_event.t -> unit)
  -> ?execution_store:execution_store
  -> t
  -> ( [ `Complete of Types.api_response
       | `TerminalToolCompleted of Terminal_tool_receipt.t
       | `ToolsExecuted
       ]
       , Error.t )
       result

(** Detailed counterpart of {!run_turn_stream}. *)
val run_turn_stream_detailed
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> on_event:(Types.sse_event -> unit)
  -> ?on_telemetry:(Llm_provider.Telemetry_event.t -> unit)
  -> ?execution_store:execution_store
  -> t
  -> ( [ `Complete of Types.api_response
       | `TerminalToolCompleted of Terminal_tool_receipt.t
       | `ToolsExecuted
       ]
       , detailed_error )
       result

type input_response_error = Agent_types.input_response_error =
  | Input_not_current of Agent_input_request.settlement_error
  | Input_checkpoint_failed of Error.t

(** Apply a response to the exact current run/request, then consume the pending
    wait at the same owned mutation boundary. A stale or repeated response is a
    typed refusal without mutation. Uses the owner's canonical question.
    Every response appends one User message for the canonical question. [Answer]
    carries its JSON; [Declined] and [Timeout] append distinct explicit settlement
    observations without inventing an answer. [Timeout] is caller-reported and
    does not install a timer or infer expiry from elapsed time.
    The candidate messages and consumed wait reach the configured checkpoint
    sink before the in-memory mutation. A sink error leaves the Agent unchanged
    and requires its host to reconcile any uncertain external commit.
    Successful settlement permits {!run_turn_stream} or an equivalent driver. *)
val provide_input
  : t -> Agent_input_request.pending -> Hooks.elicitation_response
  -> (unit, input_response_error) result

(** {1 Handoff} *)

(** Run on the caller's continuation. Handoff targets are available only
    to this invocation. They cannot replace an eager or deferred tool.
    Input waits, execution history and lifecycle remain on the caller.
    After [InputRequired], answer on this agent with {!provide_input}.
    Continuing with {!run_turn_stream} does not restore the targets.
    To offer handoffs on a new input, pass the targets again to
    [run_with_handoffs] or [run_with_handoffs_blocks]. *)
val run_with_handoffs
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> ?execution_store:execution_store
  -> t
  -> targets:Handoff.handoff_target list
  -> string
  -> (Types.api_response, Error.t) result

val run_with_handoffs_blocks
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> ?execution_store:execution_store
  -> t
  -> targets:Handoff.handoff_target list
  -> Types.content_block list
  -> (Types.api_response, Error.t) result

(** {1 Checkpoint / Resume} *)

(** [resume ... ?checkpoint_sink ()] restores messages, usage, turn count, and
    the default context from a checkpoint. If [config] is supplied, it is the
    complete caller-owned runtime configuration. Otherwise, configuration fields
    represented by the checkpoint are restored over current defaults, and
    non-persisted runtime fields use those defaults. The optional sink is the same caller-owned
    turn-boundary checkpoint sink used by {!create}. It is not stored in
    {!options}; pass it explicitly when resumed turns should continue emitting
    crash-recovery checkpoints. [options.provider_config] uses the same
    exact-carrier contract as {!create}.
    [context_fit_admission], [model_input_projection], and
    [pre_dispatch_serialization_observer] must be supplied again when a resumed
    Agent should retain opt-in provider-fit enforcement, caller-owned
    provider-message projection, and pre-dispatch serialization evidence.
    An exact provider target is frozen after the effective config overlay.
    Incompatible stored reasoning returns a typed error before construction by
    default. [options.reasoning_source_change = Exclude_unselected] explicitly
    provisionally restores valid foreign artifacts while retaining the complete
    checkpoint. Dispatch uses the actual prepared tool presence after codec
    suppression and excludes only reasoning outside the target's replay
    obligation; reasoning inside it is refused as
    [Api (InvalidRequest { reason = Attempt_rejected })].
    [preserve_thinking = Some false] alone admits exclusion
    only when the resolved dialect actually excludes replay. Dispatch
    revalidates the effective messages and target after hooks. Provider-unconfigured
    non-dispatch restoration remains supported. *)
val resume
  :  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> media_store:History.media_store
  -> checkpoint:Checkpoint.t
  -> ?tools:Tool.t list
  -> ?context:Context.t
  -> ?options:options
  -> ?context_fit_admission:context_fit_admission
  -> ?model_input_projection:model_input_projection
  -> ?pre_dispatch_serialization_observer:pre_dispatch_serialization_observer
  -> ?serialization_executor:serialization_executor
  -> ?checkpoint_sink:checkpoint_sink
  -> ?config:Types.agent_config
  -> unit
  -> (t, Agent_checkpoint.resume_error) result

val checkpoint : ?session_id:string -> ?working_context:Yojson.Safe.t -> t -> Checkpoint.t

(** {1 Lifecycle} *)

val last_raw_trace_run : t -> Raw_trace.run_ref option
(** Completed raw-trace evidence for this agent's current lifecycle run ID.
    Other agents finishing on the same sink do not replace this reference.
    [None] when this execution has no completed trace; a previous run from a
    reused sink is never substituted. Historical traces remain available
    through [Raw_trace_query]. *)
val lifecycle_snapshot : t -> lifecycle_snapshot option

(** {1 Internal (testing only -- do not use in production code)} *)

val set_state : t -> Types.agent_state -> unit
val update_state : t -> (Types.agent_state -> Types.agent_state) -> unit

val set_lifecycle
  :  t
  -> ?current_run_id:string
  -> ?worker_id:string
  -> ?runtime_actor:string
  -> ?last_error:string
  -> ?accepted_at:float
  -> ?ready_at:float
  -> ?first_progress_at:float
  -> ?started_at:float
  -> ?last_progress_at:float
  -> ?finished_at:float
  -> Agent_lifecycle.lifecycle_status
  -> unit

val base_messages : t -> Types.message list
