(** Keeper projection for the official Claude Code subscription runtime. *)

module For_testing : sig
  (** Typed carriage of Claude Code client errors into agent-core errors, the
      twin of [Keeper_codex_runtime.For_testing.codex_error_to_core_error].
      Pinned by [test_keeper_claude_code_runtime]. *)
  val claude_error_to_core_error :
    Runtime_claude_error.error -> Agent_core.Error.t

  val claude_error_to_core_error_for_account :
    account:Runtime_claude_account.authorized_account ->
    Runtime_claude_error.error ->
    Agent_core.Error.t

  val observe_stream_native_action :
    turn_count:int ->
    observe:(official_turn:int -> identity:Runtime_native_tools.action_identity ->
      tool_name:string -> unit) ->
    Runtime_claude_stream_event.stream_event -> unit
  val host_stop_turn_identity : session_id:string -> turn_count:int -> string
  (** Deterministic durable identity used when a dynamic-tool host stop arrives
      before Claude emits its terminal result-frame turn id. *)

  val start_seed_projection
    :  input_source:Keeper_request_source.t ->
    capacity_bytes:int
    -> ?carried_front_seed:Keeper_carried_front.seed_reader
    -> ?librarian_front:Keeper_turn_driver_try_provider.continuity
    -> ?on_carried_front:Keeper_official_client_host.carried_front_observer
    -> turn_start:Keeper_carried_front.turn_start
    -> ?on_model_input_window_observation:
         (Runtime_model_input_tail_window.window_observation -> unit)
    -> keeper_name:string
    -> runtime_id:string
    -> Agent_core.Types.message list
    -> (Agent_core.Types.message list, Agent_core.Error.t) result
  (** The start seed this lane composes: the capacity's cut and the seeded
      front, whichever names the later atom. Pinned by
      [test_keeper_claude_code_runtime]. *)

  val unbounded_capacity_bytes : int
  (** [capacity_bytes] of a turn's first attempt, before a typed overflow
      narrows it. *)

  val observe_resume_shrink_capacity
    :  input_source:Keeper_request_source.t
    -> capacity_bytes:int
    -> turn_start:Keeper_carried_front.turn_start
    -> keeper_name:string
    -> runtime_id:string
    -> Agent_core.Types.message list
    -> (int option * int option, Agent_core.Error.t) result
  (** Run the projection under [Runtime_claude_turn.Resume] and return
      the observed next capacity and floor, in bytes. *)

  val session_failure_of_client_error
    :  Runtime_claude_error.error
    -> Keeper_official_client_session_store.failure
  (** Typed map from a Claude Code client error to the failure the session
      record keeps. A typed context overflow becomes [Input_rejected] so the
      session admission fence can hold instead of auto-replaying. *)

  val session_failure_of_attempt
    :  session_mode:Runtime_claude_turn.session_mode
    -> gate_continuation:bool
    -> Runtime_claude_error.error
    -> Keeper_official_client_session_store.failure
  (** The failure an attempt records. A Gate continuation's resume
      refused as a context overflow is [Vendor_session_full], carrying whether
      a response or tool effect was observed first; everything else is
      {!session_failure_of_client_error}. *)

  val request_context_of_request_input
    :  Runtime_claude_turn.request_input
    -> Runtime_observation.request_context

  val completed_turn_response
    :  latency_ms:int
    -> turn_id:string
    -> model:string
    -> text:string
    -> turn_total:Runtime_claude_turn.turn_usage option
    -> Agent_core.Types.api_response
end

val run :
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?on_guidance_prepared:(unit -> (unit, Agent_core.Error.t) result) ->
  ?on_official_execution_ready:(unit -> (unit, Agent_core.Error.t) result) ->
  input_source:Keeper_request_source.t ->
  media_store:Agent_core.History.media_store ->
  ?argument_source:Keeper_official_client_host.argument_source ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?official_task_reference:Keeper_official_task_reference.t ->
  ?composed_context:(unit -> Keeper_official_client_host.composed_context option) ->
  accepts_image_input:bool ->
  ?required_native_posture:Runtime_native_tools.posture ->
  ?official_client_continuation:Keeper_semantic_execution.official_client_checkpoint ->
  runtime_id:string ->
  autocompact_window:Runtime_claude_command.autocompact_window option ->
  (* The selected runtime's declared window, passed on start and resume
     alike ({!Runtime_claude_command.config}). *)
  configured_reasoning_effort:Llm_provider.Reasoning_effort.t option ->
  keeper_name:string ->
  ?keeper_turn_id:int ->
  pre_tool_rejects:Keeper_official_client_host.rejected_tool_call list ref ->
  base_path:string ->
  outbox_viewer:Keeper_client_tool_outbox.viewer ->
  read_retained_media:Keeper_client_tool_outbox.media_reader option ->
  (* The lane walk's shared reader for retained host Audio/Document results.
      [None] preserves the original-only carrier, including a sessionless input.
      This Text surface needs readings even on a native-media-capable lane. *)
  goal:string ->
  goal_blocks:Agent_core.Types.content_block list option ->
  system_prompt:string ->
  tools:Agent_core.Tool.t list ->
  ?loading_plan:Keeper_official_client_host.loading_plan ->
  initial_messages:Agent_core.Types.message list ->
  model_input_projection:Keeper_history_projection.t option ->
  on_transmitted_model_input:
    (Keeper_official_client_host.transmitted_model_input -> unit) ->
  hooks:Agent_core.Hooks.hooks option ->
  context_injector:Agent_core.Hooks.context_injector option ->
  context:Agent_core.Context.t option ->
  ?terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
  ?on_model_input_window_observation:
    (Runtime_model_input_tail_window.window_observation -> unit) ->
  ?carried_front_seed:Keeper_carried_front.seed_reader ->
  ?librarian_front:Keeper_turn_driver_try_provider.continuity ->
  ?on_carried_front:Keeper_official_client_host.carried_front_observer ->
  turn_start:Keeper_carried_front.turn_start ->
  history_front:Keeper_turn_history.front ->
  ?on_official_client_tool_boundary:
    (tool_name:string -> (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result) ->
  ?on_official_client_result_handoff:
    (invocation:Agent_core.Tool_contract.Invocation.t -> content:string -> unit) ->
  ?on_native_tool_progress:
    (block_index:int -> tool_call_id:string option -> Runtime_native_tools.progress -> unit) ->
  ?on_provider_retry:(Runtime_claude_api_retry.t -> unit) ->
  (* Exact session-owned root provider retry. No tool identity, model content,
     fallback, request delivery or execution receipt is inferred. *)
  ?on_native_tool_completion:
    (block_index:int -> tool_call_id:string option -> Runtime_native_tools.completion -> unit) ->
  ?on_child_content_observation:(Keeper_claude_task_binding.child_observation -> unit) ->
  (* Complete child content is delivered separately with original-parent input
     binding or typed refusal preserving actual content. This callback shares
     the invocation's task binding when both are subscribed and emits no root
     Agent Core content/lifecycle, usage, native completion or receipt. Display,
     redaction and persistence are responsibilities of its separate consumer. *)
  ?on_native_task_observation:(Keeper_claude_task_binding.bound -> unit) ->
  (* Task metadata carries exact private input evidence and keeps its registered
      native occurrence after the spawning
      call closes. It emits no model content, native completion or receipt.
      Journal/UI transport is a separate consumer of this callback. *)
  ?on_native_action:(official_turn:int ->
    identity:Runtime_native_tools.action_identity -> tool_name:string -> unit) ->
  ?on_usage_report:(Keeper_client_usage_report.t -> unit) ->
  ?on_tool_execution:
    (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit) ->
  (* Each MASC tool call's committed execution id, named by the stream block
     that opened it. *)
  event_bus:Agent_core.Event_bus.t option ->
  raw_trace:Agent_core.Raw_trace.t option ->
  ?live_stream_consumer:bool ->
  (* Whether [on_event] forwards user-visible text deltas to a live consumer
     (e.g., SSE/TUI chat stream). Defaults to [Option.is_some on_event]. When
     true, emitting non-empty [Text_delta] fences same-turn failover so a
     backup candidate cannot splice a duplicate reply onto already-streamed
     tokens. *)
  on_event:(Agent_core.Types.sse_event -> unit) option ->
  account:Runtime_claude_account.authorized_account ->
  (* The account the CLI starts on ({!Runtime_account_access.authorize}). The
     turn reads the account home, its environment and its quota window from
     this value, not from [config]. *)
  config:Runtime_execution.claude_code ->
  unit ->
  Keeper_official_client_attempt.outcome
(** One Claude Code candidate result plus the explicit tool-effect observation
    available at its runtime boundary. Preflight failures remain
    [No_effect_observed]. Under [full] the adapter fails closed with
    [Observation_unavailable] once the model turn is dispatched. Under [none]
    and [read] every effect passes through a MASC handler, so the disposition
    follows what was observed: an [Effect_possible] handler entered, response
    text delivered, or a built-in the grant does not name.

    [configured_reasoning_effort] comes from the selected runtime snapshot,
    without re-resolving its ID. Absent effort leaves the request unset;
    [Some None_] explicitly requests disabled thinking. Hooks can replace or
    clear effort before the existing model/CLI admission. [config.timeout_s]
    bounds admission; after admission the turn has no window.

    [on_model_input_window_observation] receives how much of the offered
    history this turn actually carried. The Agent Core path reports the same
    reading through [Keeper_turn_driver]'s callback of that name; without it
    here, every official-client turn record was written with no window and no
    input composition, which is what [/context] reads.

    [carried_front_seed] names where the start seed begins: the range the
    newest completed turn record on this history carried, whichever runtime
    measured it ({!Keeper_official_client_host.carried_start_range}). The
    capacity a typed overflow narrowed the turn to still cuts, and the range
    starts at whichever of the two positions is later, so a turn seeded from a
    narrow range does not widen it and the capacity does not undo the seed.
    [turn_start] is where the range starts when no seed names a front: the
    end of the last completed turn on this history, 0 when it has none, and
    the newest atom alone when that boundary is unknown (RFC
    keeper-context-window-in-tokens §13.4). A caller that passes no seed
    starts there, inside the capacity.

    [librarian_front] hands over the turn's continuity
    ({!Keeper_turn_driver_try_provider.read_keeper_continuity}): the Memory
    writer's read end, with the working state it committed carried in place
    of the atoms before it when there is one, and nothing carried for them
    otherwise. It wins when it is at or past the seed that holds, or the
    capacity's cut when no seed holds, so the range never moves back behind
    either; [turn_start] is not weighed against it, since it is where a range
    with no read end begins. The capacity cuts before the working state is
    known, so whether it goes is decided by
    {!Keeper_official_client_host.compose_librarian_range}: it is
    carried only where it displaces none of the range's atoms, and otherwise
    the read end goes alone and the turn is not refused. Without
    [librarian_front] the turn has no read end.

    [on_carried_front] receives the front the range started from and the
    range's bytes in the canonical encoding, once per composition that cut a
    range (the zero-history floor cuts none). The caller records where the
    request starts, as the Agent Core lane does for its own request
    ({!Keeper_request_start.record}).

    The CLI checks its login after the host validates the hook result.
    A failed check skips history projection, retained-result loading and
    session claim. Each new attempt checks the login again.

    [on_transmitted_model_input] fires from [on_prompt_sent] once the
    client input has been written. A failed login reports no transmission.

    It reports [Whole_input_transmitted] only on a start, the one branch
    whose prompt carries the history. A [Resume] reports
    [Held_by_client_session]: the accumulated conversation is the CLI's, not
    this process's, so it cannot be measured here.

    On a [Resume] Claude Code sends the system prompt it recorded at the
    session's first launch, not the [--system-prompt-file] this process
    writes, until the conversation is compacted. The resume prompt is
    therefore {!Keeper_official_client_host.resume_prompt}: of the per-turn
    context carrier's blocks, the Librarian working state and the historical
    task reference, the ones the session does not already hold as sent, in
    front of the goal. Any other per-turn System message must carry one of
    the markers {!Keeper_official_client_host.is_carried_on_resume} reads, or
    a resumed session never sees it. The canonical conversation is not sent,
    and the session's context frontier records [Held_by_vendor_session].

    [composed_context] is read once the turn's hooks have run and names the
    typed blocks behind the context carrier they returned, so each block is
    held and re-sent on its own; without it, or when it names other text,
    the carrier is one carried context. The frontier records what the session
    holds after the turn. A turn in which the client reports a
    [compact_boundary] settles holding nothing, since the compacted
    conversation keeps a summary rather than the copies it was sent. A resume reports no window observation and no
    carried front: the range the projection measures is not what it sends.

    A context overflow on a [Resume] is the vendor's own conversation, which a
    smaller range does not change. Without a continuation the shrink retry
    starts fresh and carries the shrunk range; a Gate continuation, bound to
    its original session, ends the turn on the typed overflow instead, and the
    session is recorded [Vendor_session_full] whether or not a response or tool
    effect came first: the Gate operation fails for good and the next ordinary
    turn starts a fresh session.

    On a start the system prompt file carries the Keeper prompt and the System
    messages, and the prompt carries the retained tool results
    ({!Keeper_client_tool_outbox.carrier_message}), the history and the goal.
    The retained results are a System message kept out of the file: Claude Code
    never compacts its system prompt, so there they would take the same part of
    the window after every compaction. On a start and on a resume the file holds
    {!Keeper_client_tool_outbox.standing_notice} instead, which still says
    that results of earlier calls were waiting once a compaction has summarised
    them.

    A {!Keeper_request_source.Sessionless} input always starts, as
    [Runtime_claude_turn.Start_unsaved]: the client saves no transcript of
    it in the account home, and a settled session the store holds under
    [base_path] and [keeper_name] is not resumed. When it ends, or fails
    with a transient failure ([Pre_dispatch_failed], [Spawn_resources_busy],
    [Owner_stopped_turn]), the store goes back to the binding it held before
    the claim, so a settled session stays the one the next [Keeper_history]
    input resumes; the unsaved session is never named there. Any other
    failure records a recovery, as on every run, and the next
    [Keeper_history] input starts a new session. A [Keeper_history] input
    starts as [Start] and resumes the settled session. *)

(** [project_messages ~started_at messages] splits a Start's messages the way
    its first prompt carries them: each System message as encoded text for the
    system prompt file, every other role as one
    {!Keeper_official_client_context_codec.to_json} entry of the history, both
    in order and both rendered as a session seeded at [started_at]. Exposed so
    the replayed-result-age eval renders history through the same projection
    (RFC replayed-tool-results-carry-their-time §6.1). *)
val project_messages :
  started_at:float ->
  Agent_core.Types.message list ->
  (string list * Yojson.Safe.t list, 'e) result

(** [initial_turn_prompt ~session_started_at ~history ~goal] is the envelope a
    Start sends after the composed start context: [goal] alone when [history]
    is empty, otherwise the [masc.claude-code.initial-turn.v2] object holding
    [session_started_at] (RFC 3339), the history and the goal. *)
val initial_turn_prompt :
  session_started_at:float -> history:Yojson.Safe.t list -> goal:string -> string
