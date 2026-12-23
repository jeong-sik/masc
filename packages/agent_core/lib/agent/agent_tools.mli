(** Tool execution helpers — lookup, hooks, event bus, and declared Eio
    scheduling.

    These functions are parameterized by explicit fields rather than [Agent.t]
    to avoid circular module dependencies ([Agent_tools] is compiled before
    [Agent]).

    @stability Internal
    @since 0.93.1 *)

(** {1 Hook invocation} *)

(** Invoke a hook, recording the decision via optional [on_hook_invoked] callback
    and [tracer] span. The callback receives the exact invocation for tool
    events and [None] for turn-level events. Returns the hook's decision. *)
val invoke_hook
  :  ?on_hook_invoked:
       (invocation:Tool_contract.Invocation.t option
        -> hook_name:string
        -> decision:Hooks.hook_decision
        -> detail:string option
        -> unit)
  -> tracer:Tracing.t
  -> agent_name:string
  -> turn_count:int
  -> hook_name:string
  -> (Hooks.hook_event -> Hooks.hook_decision) option
  -> Hooks.hook_event
  -> Hooks.hook_decision

(** {1 Single tool execution} *)

type tool_index

(** Build a stable lookup index for the current tool set.

    Exact tool-name lookups preserve first-match list semantics. AGENT_CORE does not
    alias or fuzzy-match names; the one normalization it performs is
    {!strip_registered_suffix}, recovering provider-fused call numbers. *)
val build_index : Tool.t list -> tool_index

(** [find_in_index index name] resolves only the exact registered name. *)
val find_in_index : tool_index -> string -> Tool.t option

(** [strip_registered_suffix ~available requested] is [Some registered] when
    [requested] is exactly one name of [available] extended by [0-9.]
    characters alone — the shape GLM-family providers emit by fusing a
    per-call sequence number onto the tool name ([Execute1139645993.1]).
    Alphabetic and underscore tails, unknown stems, and prefixes matching
    more than one registered name return [None]; the caller keeps its
    exact-match answer for those. *)
val strip_registered_suffix : available:string list -> string -> string option

(** What survives into the conversation history for one provider turn.
    [admitted] keeps every non-tool block untouched and rewrites each routable
    tool call to the registered name dispatch will use; [rejected_names] holds
    the wire name of every call dropped because no registered tool answers it,
    in arrival order, one entry per dropped call.
    [tool_source_map] preserves the exact pre-admission ToolUse ordinal for
    every surviving tool schedule entry and the complete pre-admission ToolUse
    inventory, so consumers never reconstruct either fact from a provider-owned
    call id. Name recovery retains both the original provider identity and
    registered name in that same source mapping.

    Dropping is the point. A name the index cannot answer is replayed to the
    model on every later request as a well-formed example of calling that
    tool, and the model reproduces it (masc#29337: 115 identical calls over
    2h17m, unchanged across a provider switch). The raw wire name is still
    recorded in the raw trace.

    Dropping the block is not the same as saying nothing. The names are kept
    so the turn can tell the model which call it refused: the model cannot
    read its own dropped block back out of the transcript, so a refusal that
    withholds the name leaves it nothing to correct. Live 2026-09-02: one
    conversation carried six such notes, every one of them for a single
    unnamed call. *)
type tool_use_admission =
  { admitted : Llm_provider.Types.content_block list
  ; retained_content_indices : int list
  ; rejected_names : string list
  ; tool_source_map : Hooks.admitted_tool_source_map
  }

val admit_tool_use_names
  :  stop_reason:Llm_provider.Types.stop_reason
  -> unreadable_tool_uses:Llm_provider.Types.unreadable_tool_use list
  -> tool_index
  -> Llm_provider.Types.content_block list
  -> tool_use_admission
(** Only [StopToolUse] admits readable ToolUse blocks. Every other final stop
    reason keeps non-tool content and exact source indices but produces no tool
    source inventory, unreadable inventory or synthetic name refusal. Raw traces
    retain the original provider blocks before this canonical narrowing.

    [unreadable_tool_uses] are the response's calls whose arguments were not
    one JSON object. They are not in the blocks and are never admitted, but
    they hold places in [tool_source_map]: the inventory counts every tool call
    the response sent, as a stream that counted its tool blocks saw them. *)

val describe_rejected_names : string list -> string
(** Render [rejected_names] for the sentence the model reads: distinct names in
    arrival order, quoted, each clipped on a UTF-8 boundary, and the list
    itself clipped with a count of what it left out. Bounded on both axes
    because the sentence lands in a User message, which the transcript replays
    on every later request. *)

val describe_unreadable_tool_uses : Llm_provider.Types.unreadable_tool_use list -> string
(** Render calls whose arguments were not one JSON object for the sentence the
    model reads: each quoted tool name with the parser's account of where the
    text broke. The account can quote the few bytes the parser stopped at; the
    argument text itself is never repeated. Names and accounts are clipped
    on UTF-8 boundaries and the list carries a count of what it left out, under
    the same bounds as [describe_rejected_names]. *)

type tool_failure_kind = Types.tool_failure_kind =
  | Validation_error
  | Recoverable_tool_error
  | Non_retryable_tool_error
  | Reported_tool_error
  | Unattributed_tool_error
  | Writer_exited_tool_error

type tool_execution_result =
  { invocation : Tool_contract.Invocation.t
  ; tool_name : string
  ; input : Yojson.Safe.t
    (** Exact input received from the typed [ToolUse] block. Validation never
        rewrites this value. *)
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; outcome : Types.tool_result_outcome
  }

type batch_completion =
  | Continue_after_batch
  | Terminal_completed of Tool_contract.Invocation.t
  | Terminal_failed of
      { invocation : Tool_contract.Invocation.t
      ; effect_disposition : Tool_contract.failure_effect_disposition
      ; detail : string
      }

type execution_report =
  { completed_results : tool_execution_result list
  ; completion : batch_completion
  }

type execution_error =
  | Hook_execution_failed of
      { hook_name : string
      ; stage : Hooks.hook_stage
      ; tool_name : string
      ; invocation : Tool_contract.Invocation.t
      ; detail : string
      }

(** Terminal cause observed while dispatching a scheduled tool batch.

    Ordinary observer failures are values at this boundary so every sibling
    already running in the same concurrent batch can finish.  The pipeline
    re-raises [Observer_failure] with the captured backtrace only after it has
    committed [completed_results]. Failures are selected across the whole batch:
    durability dominates observer failure, which dominates hook failure. Equal
    priorities preserve original [ToolUse] order. *)
type execution_failure_cause =
  | Hook_failure of execution_error
  | Durability_failure of
      { invocation : Tool_contract.Invocation.t
      ; detail : string
      }
  | Observer_failure of
      { invocation : Tool_contract.Invocation.t
        (** Exact occurrence whose observer failed. *)
      ; exception_ : exn
      ; backtrace : Printexc.raw_backtrace
      }

(** A terminal batch failure together with every tool result that completed
    before, or concurrently with, that failure.  Results remain in original
    [ToolUse] order. *)
type execution_failure =
  { completed_results : tool_execution_result list
  ; completion : batch_completion
  ; cause : execution_failure_cause
  }

(** Find a tool by name and execute it, invoking [PostToolUse] (and
    [PostToolUseFailure] on error) hooks. Publishes [ToolCalled] and
    [ToolCompleted] events to the event bus. A failed post-execution hook is
    returned as [Hook_execution_failed] after the actual tool completion has
    been observed; it is never rewritten as a retryable tool result. An
    ordinary hook observer, tracer, or event-bus failure is re-raised with its
    original backtrace only after completion observers have run. *)
val find_and_execute_tool
  :  context:Context.t
  -> tools:Tool.t list
  -> hooks:Hooks.hooks
  -> event_bus:Event_bus.t option
  -> tracer:Tracing.t
  -> agent_name:string
  -> ?correlation_id:string
  -> ?run_id:string
  -> ?on_hook_invoked:
       (invocation:Tool_contract.Invocation.t option
        -> hook_name:string
        -> decision:Hooks.hook_decision
        -> detail:string option
        -> unit)
  -> invocation:Tool_contract.Invocation.t
  -> string
  -> Yojson.Safe.t
  -> (tool_execution_result, execution_error) result

(** {1 Tool scheduling and execution} *)

(** Execute tool-use content blocks using the declared execution mode.

    Non-[ToolUse] blocks in the input list are filtered out before
    execution — only [ToolUse] blocks produce result triples.

    Scheduling is deterministic:
    - [Tool_contract.Concurrent] calls in the same contiguous batch may overlap.
    - [Tool_contract.Serial] calls run one-at-a-time in input order and separate
      concurrent batches.
    - Tools without a declared descriptor default to [Tool_contract.Serial].

    For each [ToolUse] block, applies the [PreToolUse] hook before execution.
    [ElicitToolApproval] is settled synchronously through the caller-owned
    [tool_approval] callback before any invocation is opened. Only
    [Hooks.Approved] admits the exact call; [Denied] and [Timed_out] return
    deterministic blocked tool results. Generic [ElicitInput]/[Answer] never
    grants execution authority. A missing approval callback fails closed as
    [Hook_failure]. AGENT_CORE installs no timer and persists no pending request at
    this boundary; [Timed_out] means the caller enforced and reported its own
    deadline. A non-reserved callback exception becomes [Hook_failure] before
    execution, while cancellation and other reserved exceptions propagate.

    An ordinary tool-handler exception is localized to that call as a
    non-retryable tool result. A terminal tool-handler exception propagates
    with its original backtrace because no typed pre-effect proof exists and a
    second provider turn would be unsafe. Typed hook failures and ordinary
    observer failures are returned as values after the current concurrent batch
    has joined, so they do not cancel sibling tool handlers. [Out_of_memory],
    [Stack_overflow], [Sys.Break], and cancellation still propagate through the
    surrounding Eio scope.

    [on_tool_execution_started] and [on_tool_execution_finished] are
    caller-owned lifecycle observers. Their failures, event-bus publication
    failures, journal projection failures, and tracer failures propagate to the
    caller through [Observer_failure]; AGENT_CORE never hides an observer failure.

    [Block] produces a model-visible deterministic result without emitting
    tool-execution lifecycle callbacks or durable events, because no tool ran.

    When an Agent-owned execution provider is bound internally, its recursive execution journal is
    the sole tool-effect authority: AGENT_CORE durably opens the exact invocation and
    commits an attempt before the handler, atomically settles the exact result,
    and replays a settled result without rerunning observers or the handler.
    Restored unattempted occurrences preserve their original invocation schedule
    only when current completion agrees, and still require current preparation
    and the current pre-execution gate. Persisted identity is not permission.
    A response with a terminal tool among other calls is refused as a whole
    before any invocation is opened. A resumed response that already has an
    invocation was admitted, so it is not refused again: a call that has not
    started and whose tool is terminal now is refused by itself. Its refusal is
    settled as its durable result, without a hook or an approval, and the
    recorded results of the other calls are returned.
    Legacy [journal] Tool_called/Tool_completed projections are suppressed on
    this path. A durability failure dominates hook and observer failures because
    effect-outcome truth must not be hidden.

    Descriptor-owned resource preparation runs only after terminal-mix
    admission and public schema validation, before tool effects. An opaque
    prepared call carries its exact input and handler through the same
    PreToolUse, durable invocation, and observer boundaries. Within a scoped
    region, every earlier conflicting occupied resource is an ordering edge;
    a successor becomes ready once its actual predecessors settle. Waiting on
    a predecessor does not hold back independent ready calls.
    Static [batch_index] and [batch_size] remain planned wave coordinates, not
    synchronization barriers.
    The region's initial root cohort is admitted together. A known hook,
    observer or durability failure prevents admission of later successors;
    already-admitted roots and started successors settle and retain their
    actual results. An ordinary model-visible tool error keeps its existing
    non-aborting behavior. Read-only concurrent regions and ordinary
    Serial calls remain barriers around scoped effects. Preparation resources
    remain live through execution and observers and close on cancellation or
    failure. Calls without scoped descriptors keep their existing path.

    On success, returns one [tool_execution_result] per [ToolUse] block in the
    same relative order as the input. On failure, [completed_results] retains
    every completed result in that order alongside the terminal cause. Serial
    work after a failure is not started; already-admitted concurrent siblings
    finish under their declared structured-concurrency region. *)
val execute_tools
  :  context:Context.t
  -> tools:Tool.t list
  -> hooks:Hooks.hooks
  -> ?tool_approval:Hooks.tool_approval_callback
  -> event_bus:Event_bus.t option
  -> tracer:Tracing.t
  -> agent_name:string
  -> turn_count:int
  -> usage:Types.usage_stats
  -> ?correlation_id:string
  -> ?run_id:string
  -> ?before_tool_execution:(unit -> unit)
  -> ?on_tool_execution_started:
       (invocation:Tool_contract.Invocation.t
        -> tool_name:string
        -> input:Yojson.Safe.t
        -> unit)
  -> ?on_tool_execution_finished:
       (invocation:Tool_contract.Invocation.t
        -> tool_name:string
        -> content:string
        -> is_error:bool
        -> unit)
  -> ?on_hook_invoked:
       (invocation:Tool_contract.Invocation.t option
        -> hook_name:string
        -> decision:Hooks.hook_decision
        -> detail:string option
        -> unit)
  -> Llm_provider.Types.content_block list
  -> (execution_report, execution_failure) result

(** Recover terminal completion exclusively from immutable persisted
    invocations and their exact durable results. The current tool catalog is
    deliberately absent from this boundary. *)
val recovered_batch_completion
  :  invocations:Tool_contract.Invocation.t list
  -> Llm_provider.Types.content_block list
  -> (batch_completion, Error.t) result
