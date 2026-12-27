(** Keeper projection for the official Codex app-server turn runtime. *)

type successful_tool_completion =
  | No_successful_tool_completion
  | Successful_tool_completion

type attempt_outcome =
  { outcome : Keeper_official_client_attempt.outcome
  ; successful_tool_completion : successful_tool_completion
  }
(** One Codex candidate result plus two distinct typed tool facts observed
    while producing it. The outer runtime-lane owner consumes
    [outcome.effect_disposition] as retry authority;
    [successful_tool_completion] only proves that a handler returned a
    successful result and can therefore support accepting a tool-only
    terminal. *)

val request_context_of_last_usage :
  Runtime_codex_turn.last_usage -> Runtime_observation.request_context
(** The turn's newest occupancy reading as a runtime observation. A counted
    request is a measured request; the post-compaction estimate carries
    {!Turn_input_provenance.Context_estimate}, so a durable record or a reader
    can tell the two apart. Pure: no I/O, no clock. *)


val session_failure_of_client_error :
  Runtime_codex_error.error ->
  Keeper_official_client_session_store.failure
(** Which session-store failure a client error settles the claim as. The
    handshake's [account/read] refusal is a pre-dispatch failure -- nothing
    of the exchange touched the session -- while an RPC error on
    [thread/resume] itself stays protocol-failed, because that resume was
    really refused. Pure: no I/O, no clock. *)

val run :
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?on_guidance_prepared:(unit -> (unit,Agent_core.Error.t) result) ->
  ?on_official_execution_ready:(unit -> (unit,Agent_core.Error.t) result) ->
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
  context_window:int option ->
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
  ?librarian_front:Keeper_turn_continuity.continuity ->
  ?on_carried_front:Keeper_official_client_host.carried_front_observer ->
  turn_start:Keeper_carried_front.turn_start ->
  history_front:Keeper_turn_history.front ->
  ?on_official_client_tool_boundary:
    (tool_name:string -> (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result) ->
  ?on_client_event:(Keeper_client_event.t -> unit) ->
  ?on_usage_report:(Keeper_client_usage_report.t -> unit) ->
  event_bus:Agent_core.Event_bus.t option ->
  raw_trace:Agent_core.Raw_trace.t option ->
  on_event:(Agent_core.Types.sse_event -> unit) option ->
  effect_cell:Keeper_official_client_attempt.Effect_cell.t ->
  (* This attempt's reading, shared with a caller that shows the text of
     [on_event] to a reader and reports that. *)
  account:Runtime_codex_config.authorized_account ->
  (* The account the app-server starts on ({!Runtime_account_access.authorize}).
     The turn reads the account home, its environment and its quota window
     from this value, not from [config]. *)
  config:Runtime_execution.codex_app_server ->
  unit ->
  attempt_outcome
(** [context_window] and [configured_reasoning_effort] come from the selected
    runtime snapshot, without catalog re-resolution.
    An absent window keeps the account default. Absent effort leaves native
    defaults; [Some None_] explicitly requests no reasoning. Turn hooks may
    replace that effort before the native account's model admission.
    [config.timeout_s] bounds admission; after the complete [turn/start]
    write the turn has no window.

    [on_model_input_window_observation] receives how much of the offered
    history a [Start] carried. Without it the turn record is written with no
    window and no input composition, which is what [/context] reads. A
    [Resume] sends no history and reports no window.

    A [Start] carries the carried range, not the whole history
    ({!Keeper_official_client_host.carried_start_range}), and injects it into
    the new thread; a [Resume] sends none of the history. The range starts
    where the last answered request's range did ([carried_front_seed]), at the
    turn's read end ([librarian_front]) when that is later, else at
    [turn_start]. [on_carried_front] reports the front each [Start]
    composition cut, before the write, as on the Claude Code lane; a [Resume]
    reports none. When an overflow retry reaches the zero-history floor, no
    carried front is reported because no conversation atom is transmitted.

    [on_transmitted_model_input] fires once per attempt, after context injection
    is acknowledged and the complete turn/start input is written. Required
    rather than optional: a lane that reports nothing is what wrote every
    turn's input attribution on this lane as zero (masc#32995).

    [on_usage_report] receives the thread's running count from every
    [thread/tokenUsage/updated] frame of the turn, with the thread it counts,
    while the turn is still running, so a turn that ends in an error still
    reports it. A frame is not one response: repeats carry the same count.

    It reports [Whole_input_transmitted] only on a [Start], the one branch
    that injects the history into the thread. A [Resume] reports
    [Held_by_client_session]: the thread holds the conversation, and MASC sends
    only the per-turn context in front of the goal
    ({!Keeper_official_client_host.resume_prompt}), so its full model input
    cannot be measured here.

    [composed_context] is read after each attempt's turn hooks have assembled
    its context. It lets a resumed session omit unchanged blocks (including
    Recall) even when another block, such as World State or the clock, changes.
    Without it, the complete carrier is compared as one context. *)

module For_testing : sig
  val observe_failed_dispatch :
    observe_transport_uncertain:(unit -> unit) -> Runtime_codex_error.error -> unit

  (** Resolves the managed guidance for native read mode. Other postures add
      no guidance. Missing or invalid text returns an error before a session
      is claimed or a model request is dispatched. *)
  val native_posture_note : Runtime_native_tools.posture -> (string list, string) result

  (** Typed carriage of Codex app-server client errors into agent-core
      errors; rotation class per constructor is pinned by
      [test_keeper_codex_error_carriage]. *)
  val codex_error_to_core_error :
    runtime_id:string -> Runtime_codex_error.error -> Agent_core.Error.t

  (** Typed map from a Codex app-server client error to the failure the
      session record keeps. A typed context overflow becomes [Input_rejected] so the
      session admission fence holds instead of auto-replaying. *)
  val session_failure_of_client_error :
    Runtime_codex_error.error -> Keeper_official_client_session_store.failure

  (** A Gate continuation's resume that overflowed is [Vendor_session_full],
      [Activity_observed] when a tool effect came first and
      [No_activity_observed] otherwise. Any other overflow is [Effect_fenced]
      when [reading] forbids a second send, because the least input was then
      never asked for. Everything else is {!session_failure_of_client_error}. *)
  val session_failure_of_attempt :
    thread_mode:Runtime_codex_config.thread_mode -> gate_continuation:bool ->
    reading:Keeper_provider_attempt_effect.t ->
    Runtime_codex_error.error -> Keeper_official_client_session_store.failure

  val carried_projection
    :  input_source:Keeper_request_source.t ->
    capacity_bytes:int
    -> ?carried_front_seed:Keeper_carried_front.seed_reader
    -> ?librarian_front:Keeper_turn_continuity.continuity
    -> ?on_carried_front:Keeper_official_client_host.carried_front_observer
    -> turn_start:Keeper_carried_front.turn_start
    -> ?on_model_input_window_observation:
         (Runtime_model_input_tail_window.window_observation -> unit)
    -> keeper_name:string
    -> runtime_id:string
    -> Agent_core.Types.message list
    -> (Agent_core.Types.message list, Agent_core.Error.t) result
  (** The history a [Start] carries: the carried range, cut again to the
      byte capacity of the attempt. *)

  val unbounded_capacity_bytes : int
  (** [capacity_bytes] of a first attempt: nothing is cut but the range. *)

  type forgotten_thread_delete_queue
  (** Isolated per-account coalescing queue for exercising turn-end thread
      deletion serialization without touching the shared runtime queue. *)

  val create_forgotten_thread_delete_queue : unit -> forgotten_thread_delete_queue

  val enqueue_forgotten_thread_delete :
    forgotten_thread_delete_queue ->
    account_key:string ->
    keeper_name:string ->
    run_batch:((string * string) list -> unit) ->
    string list ->
    unit
  (** Enqueue forgotten thread ids onto [queue] under [account_key].
      [run_batch] receives each drained batch as [(thread_id, keeper_name)]
      pairs in arrival order, deduplicated per pending wave. *)

  val delete_forgotten_threads_after_turn :
    ?timeout_s:float ->
    keeper_name:string ->
    clock:_ Eio.Time.clock ->
    cwd:Eio.Fs.dir_ty Eio.Path.t ->
    account:Runtime_codex_config.authorized_account ->
    Runtime_codex_config.config ->
    string list ->
    unit
end
