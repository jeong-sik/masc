(** Runs one Keeper turn on its assigned lane, whichever runtime answers it.

    Owns one Keeper turn over the MASC runtime boundary. Exposes the logical
    entry points and the typed MASC/AGENT_CORE error helpers; provider- and
    model-shaped runner helpers stay behind the modules it calls. *)

(** {1 MASC/AGENT_CORE structured errors}

    Re-exported from {!Keeper_internal_error}. The manifest aliases keep the
    facade's public types identical to the internal-error SSOT instead of
    copying fresh nominal types into this interface. *)

(* [struct include ... end] strengthens every type to an alias of the SSOT's,
   which is what the hand-written [with type] list did one type at a time. It
   is written this way because [fenced_cause] and [masc_internal_error] are
   one recursive group: a [with type] on either member sees the
   other as the copy this include made, so the manifest is refused. *)
include module type of struct
  include Keeper_internal_error
end

(** {1 Turn pipeline records} *)

(** {1 Named runtime execution} *)

type output_contract = Provider_default | Tool_verdict
(** [Tool_verdict] leaves final prose unconstrained: API response_format is
    cleared and official clients use their ordinary tool-call channel. It does
    not suppress arbitrary provider transforms or validate tool arguments; the
    caller owns the typed verdict protocol. *)

type named_run_result =
  { run_result : Runtime_agent.run_result
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; selected_runtime_id : string
  ; selected_max_context : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; lane_attempt_index : int
    (** Position of the winning candidate in this turn's lane walk
        ([attempt_runtime_candidates]'s [idx], 0-based). 0 means the turn
        settled on the first candidate; a later index means the lane
        rotated past one or more failed candidates before landing here.
        This is the truth source for the execution receipt's
        [runtime_fallback_applied] / [runtime_outcome]. *)
  }

type runtime_attempt =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; supports_request_only_context : bool
  ; retains_outside_in_history : bool
  ; tool_result_inline_ceiling_bytes : int
  ; tool_surface_enabled : bool
  ; usage_report : Runtime_execution.usage_report
  }
(** Exact materialized candidate selected immediately before dispatch.
    [routing_run_id] identifies one lane walk, including reentry into the same
    Keeper turn. Together with [lane_attempt_index] it joins raw response usage
    to routed/completed/failed manifest rows. Lane
    assignment ids and later runtime-table lookups are not attempt authority.
    [tool_surface_enabled] reflects the selected runtime's tool capability,
    including Claude Code's model-level tools suppression. Hooks intersect
    this with their current tool names before advertising retrieval. *)

(** [raw_trace] must be passed explicitly. Keeper turns supply their prepared
    sink; [None] records a deliberate untraced dispatch, including sink failure.
    [on_request_observation] enables canonical journals for outer native calls
    without a direct-operation binding. Such calls require the application
    execution runtime, filesystem and a valid [keeper_name]. Journal setup or
    locator publication failure aborts before provider effects; readback failure
    is explicit evidence rather than synthesized wire settings. An official
    client sends its provider requests itself, so its call is observed as
    [No_durable_scope] with or without a direct-operation binding.
    [on_request_execution_ready] confirms native ownership after locator
    publication and official-session ownership after admission, before provider
    effects. Its typed reference distinguishes these capabilities. A
    direct-native binding cannot be replaced by this owner callback.
    [on_request_wire_observation] reports the Agent Core lane's final
    successful projection together with the serialization observation. The
    messages are serializer input, not provider-specific wire bytes or proof
    of delivery. [None] means no matching projection was observed.

    [on_reply_request] reports the exact native request whose response the
    host accepted as a completion. It uses that invocation's journal and does
    not run for a cached or unobserved response. Reply delivery is settled
    separately by the caller.

    This is not a nested Agent-call entry point. *)
val run_named :
  ?continuation_channel:Keeper_continuation_channel.t ->
  runtime_id:string ->
  ?keeper_name:string ->
  walk_owner:Keeper_walk_owner.walk_owner ->
  ?pre_tool_rejects:Keeper_official_client_host.rejected_tool_call list ref ->
  base_path:string ->
  media_store:Agent_core.History.media_store ->
  ?media_readers:Keeper_media_reading.source_readers ->
  goal:string ->
  ?goal_blocks:Agent_core.Types.content_block list ->
  ?goal_metadata:Agent_core.Types.metadata ->
  input_source:Keeper_request_source.t ->
  ?keeper_turn_ref:Ids.Turn_ref.t ->
  system_prompt:string ->
  ?masc_tools:Keeper_masc_tools.t ->
  ?tools:Agent_core.Tool.t list ->
  ?loading_plan:Keeper_official_client_host.loading_plan ->
  agent_core_tools:Agent_core.Tool.t list ->
  ?project_for_runtime:Keeper_tools_agent_core.model_tool_projection ->
  (* Keeper bundles supply this per-candidate projection. Its captured image
      admission also governs the execution hook and official-client host. *)
  ?tool_requirement:Keeper_required_tools.t ->
  ?required_native_posture:Runtime_native_tools.posture ->
  ?initial_messages:Agent_core.Types.message list ->
  ?history_front:Keeper_turn_history.front ->
  (* The stored history [initial_messages] goes on from
     ({!Keeper_turn_history.front}). The default is for a list no history is
     stored for: a turn on the Keeper's history hands its own front, whole
     or a tail. Its first message number names the atoms the turn counts, a
     compaction producer reads the messages before it to commit over the
     whole history, and an ACP session is resumed by the chain its read
     proved ({!Keeper_canonical_source}). *)
  ?argument_demotion_seed:Agent_core.Types.message list ->
  (* Raw pre-admission history; native continuations supply their retained
     initial seed. Absence leaves ToolUse inputs verbatim. *)
  ?this_turn_opening:Keeper_turn_continuity.this_turn_opening ->
  (* Whether the turn log's open [Opened] came before this turn's input, so
     its baseline is where the turn began (rules 7 and 8 of RFC
     librarian-lifecycle §4.10; {!Keeper_run_prompt.this_turn_opening}).
     A caller that does not say gets [Opened_after_its_input]: no start is
     read, and rule 8 has nothing to resend from. *)
  ?model_input_projection:Keeper_history_projection.t ->
  ?temperature:float ->
  ?accept:(Agent_core.Types.api_response -> bool) ->
  ?hooks:Agent_core.Hooks.hooks ->
  ?approval_gate:Keeper_tool_approval_gate.t ->
  raw_trace:Agent_core.Raw_trace.t option ->
  ?live_stream_consumer:bool ->
  (* Whether [on_event] delivers user-visible text deltas to a live consumer
     (e.g. SSE/TUI chat stream). Defaults to [Option.is_some on_event]. When
     true, emitting any non-empty user-visible text delta fences same-turn
     failover so a backup candidate cannot splice a duplicate reply onto
     already-streamed tokens. *)
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_yield:(unit -> unit) ->
  ?on_resume:(unit -> unit) ->
  ?agent_ref:Agent_core.Agent.t option ref ->
  ?checkpoint_sidecar:Yojson.Safe.t ->
  ?cache_system_prompt:bool ->
  ?checkpoint_sink:Agent_core.Agent.checkpoint_sink ->
  ?saved_tool_boundary_is_current:(turn:int -> bool) ->
  ?context_injector:Agent_core.Hooks.context_injector ->
  ?context:Agent_core.Context.t ->
  ?terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
  ?enable_thinking:bool ->
  ?cooperative_yield_probe:Runtime_agent.cooperative_yield_probe ->
  ?agent_core_checkpoint:Agent_core.Checkpoint.t ->
  ?native_binding:Keeper_direct_native_continuation.binding ->
  ?continue_from_checkpoint:bool ->
  ?trace_link:string * string ->
  ?event_bus:Agent_core.Event_bus.t ->
  ?on_runtime_observation:(Runtime_observation.runtime_observation -> unit) ->
  ?on_request_wire_observation:
    (runtime_id:string ->
     body_bytes:int ->
     serialized:Llm_provider.Request_wire_observer.observation option ->
     projected_messages:Agent_core.Types.message list option ->
     unit) ->
  ?on_reply_request:
    (runtime_id:string ->
     attempt:int ->
     node_id:string ->
     provider_turn:int ->
     wire:Llm_provider.Request_wire_observer.observation ->
     unit) ->
  ?on_request_attribution:
    (runtime_id:string ->
     tools:Agent_core.Tool.t list ->
     transmitted:Keeper_official_client_host.transmitted_model_input ->
     unit) ->
  ?official_client_continuation:Keeper_semantic_execution.official_client_checkpoint ->
  (* The retained client must belong to the walk. Only that client can
     resume its vendor session, even if the assignment has spares. *)
  (* Admit the retained checkpoint after guidance and before native session/call
     entry. Fallback candidates may invoke it again; consumption is idempotent. *)
  ?on_checkpoint_prepared:(unit -> (unit,Agent_core.Error.t) result) ->
  ?official_task_reference:Keeper_official_task_reference.t ->
  ?direct_scope:Keeper_execution_scope_id.t ->
  (* The chat execution this run serves: its retained receipts, and those no
     execution owns, are the ones the run may carry. A run that serves none
     (autonomous, verifier, metric hook) carries only receipts no execution
     owns. *)
  ?official_client_composed_context:
    (unit -> Keeper_official_client_host.composed_context option) ->
  ?on_official_client_tool_boundary:
    (tool_name:string -> (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result) ->
  ?on_child_content_observation:
    (attempt:Runtime_native_tasks.attempt -> Keeper_claude_task_binding.child_observation -> unit) ->
  (* Actual sealed Child decision, with frozen materialized dispatch. It is
     independent of root stream scope, current input or active native blocks. *)
  ?on_native_task_observation:
    (attempt:Runtime_native_tasks.attempt -> Keeper_claude_task_binding.bound -> unit) ->
  ?on_provider_retry:
    (attempt:Runtime_native_tasks.attempt -> Runtime_claude_api_retry.t -> unit) ->
  (* Session-owned Claude API retry with the original dispatched runtime
     attempt, independent of tools and model content. *)
  (* Frozen materialized dispatch and original input/native ownership. This
     callback is independent of active tool blocks and root stream scopes. *)
  ?on_native_tool_progress:
    (block_index:int -> tool_call_id:string option -> Runtime_native_tools.progress -> unit) ->
  ?on_native_tool_completion:
    (block_index:int -> tool_call_id:string option -> Runtime_native_tools.completion -> unit) ->
  ?on_tool_execution:
    (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit) ->
  ?on_official_client_result_handoff:
    (runtime_id:string ->
     invocation:Agent_core.Tool_contract.Invocation.t ->
     content:string ->
       unit) ->
  ?on_official_client_native_action:
    (runtime_id:string -> official_turn:int ->
     identity:Runtime_native_tools.action_identity -> tool_name:string -> unit) ->
  ?on_official_client_usage_report:
    (Keeper_client_usage_report.t -> unit) ->
  ?on_model_input_window_observation:
    (measurement:Turn_record.model_input_measurement
     -> Runtime_model_input_tail_window.window_observation
     -> unit) ->
  ?on_response_observed_model_input:
    (Turn_record.response_observed_model_input -> unit) ->
  ?on_refused_model_input:(Turn_record.refused_model_input -> unit) ->
  ?carried_front_seed:Keeper_carried_front.seed_reader ->
  ?runtime_manifest_context:Keeper_runtime_manifest.turn_context ->
  ?runtime_manifest_append:(Keeper_runtime_manifest.t -> unit) ->
  ?model_choice:Keeper_model_choice.t ->
  ?deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?fork_history:Keeper_request_tool_access.fork_history ->
  ?on_runtime_attempt:(runtime_attempt -> unit) ->
  ?on_request_observation:(Request_observation.t -> unit) ->
  ?on_request_execution_ready:(runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) ->
  ?runtime_retry_deferral:Keeper_lane_walk.runtime_retry_deferral ->
  ?checkpoint_progress:
    Keeper_checkpoint_progress.t ->
  ?attempt_continuation:
    (dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> Runtime_attempt_dispatch.continuation) ->
  ?on_runtime_attempt_error:
    (runtime_id:string ->
    attempt:int ->
    dispatch:Keeper_attempt_dispatch.t ->
    Agent_core.Error.t ->
    unit) ->
  ?on_runtime_lane_terminal_error:(Keeper_lane_walk.lane_terminal_error -> unit) ->
  ?on_deferred_runtime_consumed:(unit -> unit) ->
  ?output_contract:output_contract ->
  ?provider_config_transform:
    (Llm_provider.Provider_config.t ->
    (Llm_provider.Provider_config.t, Agent_core.Error.t) result) ->
  ?caller_lane:Standalone_lane.caller_lane ->
  (* Whose permit queue an HTTP candidate's requests join; [Keeper_work] when
     absent. A [Tool_verdict] run joins the verifier's. *)
  ?sw:Eio.Switch.t ->
  ?net:Eio_context.eio_net ->
  unit ->
  (named_run_result, Agent_core.Error.t) result
(** Run a single [Agent.run] call with MASC-driven runtime model fallback.
    Keeper-history requests deliver retained original tool results after the
    final model-input projection. Agent Core acknowledges the exact snapshot
    only after an accepted, newly observed completed response and a successful
    caller-owned assistant checkpoint save. With no checkpoint sink the
    results stay retained. Sessionless requests (a completion review, a fork
    or patch walk) do not consume them.
    MASC drives the runtime FSM directly: resolves runtime providers,
    resolves each candidate's model temperature before trying it with AGENT_CORE, and
    asks [Runtime_attempt_fsm.should_try_next] on failure.
    The runtime loop runs inside a capacity-managed queue permit.

    [attempt_continuation] supplies the request owner's explicit disposition
    at the existing retry-admission point after each concrete attempt failure.
    [Original_must_resolve] prevents a new candidate or deferred suffix even
    when the error is transient and no effect-capable tool was observed.
    Existing callers default to [Next_may_dispatch].

    [on_runtime_attempt_error] observes every typed candidate failure after
    its runtime manifest row and provider-rest evidence are recorded, before
    the next candidate runs, with [dispatch] saying whether the
    candidate's provider or client was invoked or the walk refused the
    candidate first. It does not change candidate selection or the final
    error; verifier callers use it to learn whether an attempt on the one
    runtime a [Tool_verdict] turn dispatches failed retryably.

    [on_runtime_lane_terminal_error] observes the candidate error the walk
    returns as the lane's error, with the candidate that produced it, once per
    walk that ends on a candidate's error.

    [official_client_composed_context] names the typed blocks behind the
    context carrier this turn's hooks assembled. The Claude Code lane reads it
    after its hooks run, so a resume sends only the blocks its vendor session
    does not already hold ({!Keeper_official_client_host.resume_prompt}).

    [on_request_attribution] reports what an official-client lane could
    observe of its own model input, together with the tool list that lane
    sent. It fires once per attempt on the Codex, Antigravity and Claude Code
    lanes, which assemble the wire inside the client and therefore never reach
    [on_request_wire_observation]. The Agent Core lane does not use it: its
    own serializer produced the bytes, so it reports through
    [on_request_wire_observation] instead.

    [transmitted] carries the history only when the lane started the
    conversation. On a resume it says the client's session holds the input, so
    the caller records a gap rather than attributing a local list the client
    never re-sent. [tools] is the lane's own list, not the one passed to
    [run_named]: the Claude Code lane sends [[]] to a target that declares no
    tool support.

    [loading_plan] tells the official-client lanes which of [tools] load on
    demand (#39445). The default [All_on_demand] is the shape those lanes had
    before a Keeper's tool bundle reached them, so entry points without a
    bundle keep it; {!Keeper_agent_run} passes the bundle's declaration. *)

type attempt_inference_policy =
  { attempt_enable_thinking : bool option
  ; attempt_preserve_thinking : bool option
  }

val run_fork :
  workspace:Keeper_isolated_walk.resolved_walk_base ->
  recheck:(unit -> (unit, string) result) ->
  owner:string -> runtime_id:string -> system_prompt:string -> goal:string ->
  (named_run_result, Agent_core.Error.t) result
(** A fresh session under the disposable name derived from [workspace].
    The caller supplies no agent, tool surface, history or continuation.
    Recheck authority on each candidate and after transport admission waits.
    A refusal applies to all later attempts in this walk. *)

(** How a patch walk's lane ended without an answer. *)
type patch_walk_failure =
  { error : Agent_core.Error.t  (** What {!run_named} returned. *)
  ; attempt_errors : Agent_core.Error.t list
      (** Every candidate's own failure, in walk order. [error] alone is one
          candidate's, or the lane's. *)
  ; held : Keeper_runtime_walk_evidence.held list
      (** The candidates the walk did not call, each inside the time its
          provider stated. *)
  }

val run_patch_walk :
  workspace:Keeper_isolated_walk.resolved_walk_base ->
  patch_id:string -> walk_id:Patchbay_first_class.slug -> host:string ->
  runtime_id:string -> system_prompt:string -> goal:string ->
  tools:Agent_core.Tool.t list ->
  (named_run_result, patch_walk_failure) result
(** One patch walk: a fresh session under the disposable name derived from
    [workspace], on [workspace] as its base path, with owner [Patch_walk] and
    input [Sessionless Patch_walk]. [tools] are its only tools, given to both
    the official-client and the Agent Core surface, and [Native_none] turns
    the runtime's own tools off. A walk with tools passes over a candidate
    that cannot carry them ({!Keeper_required_tools.Required}), so it never
    answers without the lookups it declares. The system prompt is cached
    ([~cache_system_prompt:true]): the walk's runs share it. No history,
    checkpoint or continuation. *)

module For_testing : sig
  val model_retry_same_account : Runtime_instance.t -> Runtime_instance.t -> bool

  val walk_input_pairing :
    Keeper_walk_owner.walk_owner -> Keeper_request_source.t -> (unit, Agent_core.Error.t) result
  (** The check {!run_named} makes before any candidate: [Ok ()] when the
      owner may take the input. *)

  val patch_walk_owner :
    patch_id:string -> walk_id:Patchbay_first_class.slug -> host:string -> Keeper_walk_owner.walk_owner

  val model_retry_candidate_admitted :
    tool_requirement:Keeper_required_tools.t ->
    Runtime_instance.t -> Llm_provider.Provider_config.t -> bool

  val model_retry_same_endpoint :
    current:Llm_provider.Provider_config.t -> Llm_provider.Provider_config.t -> bool

  val official_client_turn_start :
    session_id:string option ->
    read_boundary:(unit -> Keeper_carried_front.turn_start) ->
    Keeper_carried_front.turn_start
  (** Where an official client's carried range begins when nothing later
      names a front: the boundary read from the session trace, and
      [Turn_boundary_unknown] (the newest atom alone) for a turn with no
      session trace, never the whole history. *)

  val provider_attempt_dispatch :
    request_serialized:bool ->
    (Runtime_agent.run_result, Agent_core.Error.t) result -> Keeper_attempt_dispatch.t
  (** [Rejected_before_dispatch] when no request of the attempt was serialized
      for sending and it ended with a refusal the pipeline's route stage makes
      before sending ([Attempt_rejected], [InputCapacity], [ContextOverflow],
      [InvalidConfig]); [Dispatched] otherwise. *)

  val run_result_answered : Runtime_agent.run_result -> bool
  (** Whether the returned outcome carries a completed provider-turn witness.
      Completed/yielded outcomes have an exact ordinal even when a client's
      count is zero; [InputRequired] has no such witness. Runtime-specific or
      restored turn counts alone never clear candidate failure evidence. *)

  val read_provider_progress :
    base_path:string ->
    keeper_name:string ->
    unit -> Keeper_provider_stall.provider_progress_sample option
  (** The production watchdog's registry probe. Missing observations and read
      failures return [None]; Eio cancellation propagates. Approval waits are
      read from the shared approval registry, not copied onto the turn. *)

  val make_deferred_runtime_lane :
    assignment_id:string ->
    failed_runtime_id:string ->
    next_runtime_id:string ->
    later_runtime_ids:string list ->
    failure:Agent_core.Error.t ->
    Keeper_walk_order.deferred_runtime_lane

  val resumed_member : Keeper_walk_order.deferred_runtime_lane -> string -> Keeper_walk_order.resumed_member
  (** What the runtime is to the chain of the hint, as [run_named] reads it
      for the walk that resumes the hint. *)

  val checkpoint_after_attempt :
    ?agent_before_attempt:Agent_core.Agent.t ->
    ?session_id:string -> ?working_context:Yojson.Safe.t ->
    ?agent_ref:Agent_core.Agent.t option ref ->
    Agent_core.Agent.t option ->
    Agent_core.Checkpoint.t option

  val apply_accept :
    runtime_id:string ->
    accept:(Agent_core.Types.api_response -> bool) ->
    Runtime_agent.run_result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result

  val official_client_observation :
    keeper_name:string ->
    ?turn_id:int ->
    runtime_id:string ->
    prompt_sent_at:float option ->
    ?failed_execution:Runtime_observation.runtime_observation ->
    execution_result:(Runtime_agent.run_result, Agent_core.Error.t) result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result ->
    Runtime_observation.runtime_observation option
  (** A successful execution retains its identity and attempts when the host
      accepts or rejects it. A producer's completed execution evidence also
      survives an error result. After prompt transmission, a failure without
      that evidence remains an explicit gap. *)

  val apply_official_client_accept :
    runtime_id:string ->
    accept:(Agent_core.Types.api_response -> bool) ->
    terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
    Runtime_agent.run_result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result

  val log_modality_reroute :
    keeper_name:string ->
    assignment_id:string ->
    first_candidate_id:string ->
    Runtime_instance.t Runtime_agent.reroute_decision ->
    unit
  (** On [Reroute], logs a WARN naming the lane head, the lane candidate the
      image turn starts from, and [assignment_id]. Logs nothing otherwise (the
      caller reports the degrade). *)

  val modality_reroute_candidates :
    now:float ->
    walk:Keeper_walk_owner.walk_start ->
    deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option ->
    first_candidate:Runtime_instance.t ->
    remaining_runtimes:Runtime_instance.t list ->
    Runtime_instance.t list

  val attempt_runtimes_for_turn :
    media_walk:Runtime_instance.t list ->
    lane:Runtime_instance.t list ->
    Runtime_instance.t list

  val lane_modality_reroute_decision :
    checkpoint_messages:Agent_core.Types.message list ->
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    first_candidate:Runtime_instance.t ->
    candidates:Runtime_instance.t list ->
    Runtime_instance.t Runtime_agent.reroute_decision

  val dedupe_runtimes_preserve_order : Runtime_instance.t list -> Runtime_instance.t list
  val resolve_runtime_candidates :
    string list ->
    (Runtime_instance.t list, Agent_core.Error.t) result

  val resolve_runtime_candidate_for_attempt :
    ?on_missing:(unit -> unit) ->
    string ->
    (Runtime_instance.t, Agent_core.Error.t) result

  val selected_runtime_result :
    ?official_client_settlement:Keeper_official_client_session_store.t ->
    Runtime_instance.t ->
    lane_attempt_index:int ->
    (Runtime_agent.run_result, Agent_core.Error.t) result ->
    (named_run_result, Agent_core.Error.t) result

  val attempt_inference_policy :
    runtime_id:string ->
    fallback_enable_thinking:bool option ->
    unit ->
    attempt_inference_policy

  val attempt_runtime_candidates :
    run_attempt:
      (idx:int ->
      runtime_id:string ->
      'candidate ->
      ('result, Agent_core.Error.t) result
      * Agent_core.Checkpoint.t option
      * Keeper_provider_attempt_effect.t
      * Keeper_attempt_dispatch.t) ->
    ?pre_tool_rejects:Keeper_official_client_host.rejected_tool_call list ref ->
    ?allow_retry:
      (runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool) ->
    ?allow_accept_no_progress_retry:
      (runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool) ->
    ?retry_deferral:Keeper_lane_walk.runtime_retry_deferral ->
    ?tool_results_saved:(unit -> bool) ->
    ?attempt_continuation:
      (dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> Runtime_attempt_dispatch.continuation) ->
    ?on_attempt_error:
      (runtime_id:string ->
      attempt:int ->
      dispatch:Keeper_attempt_dispatch.t ->
      Agent_core.Error.t ->
      unit) ->
    ?on_lane_terminal_error:(Keeper_lane_walk.lane_terminal_error -> unit) ->
    ?composed_request_of:(attempt:int -> Keeper_lane_walk.composed_request) ->
    ?provider_answered:('result -> bool) ->
    ?quota_scope_of:('candidate -> Runtime_quota_window.scope option) ->
    ?candidate_backpressure_of:('candidate -> Runtime_candidate_backpressure.candidate option) ->
    ?candidate_dispatchable:('candidate -> bool) ->
    ?read_usage_after_account_refusal:('candidate -> unit) ->
    ?member_of:('candidate -> Keeper_walk_order.resumed_member) ->
    ?on_attempt_context:(has_remaining_candidates:bool -> unit) ->
    walk_owner:Keeper_walk_owner.walk_owner ->
    runtime_id:string ->
    runtime_id_of:('candidate -> string) ->
    emit_runtime_manifest:
      (?status:string ->
      ?decision:Yojson.Safe.t ->
      Keeper_runtime_manifest.event_kind ->
      unit) ->
    'candidate list ->
    ('result, Agent_core.Error.t) result
  (** [tool_results_saved] reads whether the attempt that just failed saved
      tool results; without it the walk reads [false]. A [retry_deferral] with
      [Resume_operation_checkpoint] defers a candidate to itself only when no
      [Untried] candidate is left to defer to, it reads [true], and the
      failure's route passes with time. A turn that started
      [From_runtime_retry] also defers to itself when it reads [false] and
      the connection did not open, or when a scope check alone learned
      a provider wait. Neither sent the turn. An attempt fenced with
      [Observation_unavailable] defers to itself on the same terms, even
      with candidates left: the fence stops the hand-over, not the resume.
      [member_of] says what each candidate
      is to the chain of the hint the walk resumes; without it every
      candidate is [Untried], as in a walk that resumes no hint. A walk that
      stops before its last candidate, on a failure that candidate may not
      share, defers the [Untried] candidates it did not reach, and defers no
      suffix when it reached none. With [Restart_cycle] a fenced attempt defers
      them too: the fence ends this turn, and the next one asks them first,
      unless they rest. {!Runtime_walk_laws.next_step} says which of these ends
      a failed attempt gets. *)

  val accept_no_progress_should_try_next : Agent_core.Error.t -> bool

  val lane_should_retry :
    dispatch:Keeper_attempt_dispatch.t ->
    is_last:bool ->
    allow_retry:bool ->
    allow_accept_no_progress_retry:bool ->
    Agent_core.Error.t ->
    bool
  (** The lane walk's whole advance decision after an attempt error: every
      [should_try_next] predicate in its order, then the HTTP fallback through
      [Runtime_attempt_fsm.should_try_next]. The route/walk agreement test
      calls this instead of re-typing the predicate chain, so a predicate
      added to the chain is part of the comparison without a test edit. *)

  val official_continuation_admission :
    continuation_runtime_id:string option ->
    attempt_runtime_id:string ->
    checkpoint_owner:Runtime_execution.checkpoint_owner ->
    (unit, Agent_core.Error.t) result
  (** Whether a lane candidate may take an official-client Gate or checkpoint
      continuation: another runtime than the continuation's is refused with
      {!Keeper_official_client_session_refusal.Continuation_on_other_runtime},
      which the walk moves past (#38402). *)

  val past_input_limit_of_deferral :
    Keeper_lane_walk.runtime_retry_deferral option ->
    Keeper_turn_input_limit.past_input_limit
  (** Whether a lane rolls over at the active binding's declared input limit
      ({!Keeper_turn_input_limit.Rolls_over}) or runs to a provider
      size refusal ({!Keeper_turn_input_limit.Runs_to_size_refusal}):
      both heartbeat cycles ([Restart_cycle]) and message operations
      ([Resume_operation_checkpoint]) roll over; runs with no lane continuation
      ([None]) run to size refusal (#58097). *)

end
