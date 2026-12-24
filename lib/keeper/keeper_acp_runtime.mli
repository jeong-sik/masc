(** Unified Keeper projection for persistent ACP v1 official runtimes:
    Antigravity ([agy acp]), Kimi Code ([kimi acp]), Mistral Vibe
    ([vibe-acp]), and Muse Code ([muse acp]).

    Each Keeper owns an isolated persistent child process and loopback HTTP MCP
    bridge under its own [Eio.Switch.t], amortizing CLI cold start while
    preventing cross-Keeper crash or stall blast radius. *)

val evict_keeper : keeper_name:string -> Runtime_acp_client.close_outcome
(** Stop and remove the persistent ACP child owned by [keeper_name], then say
    how every ACP host started under [keeper_name] since the last call ended,
    whoever closed it: a turn error, a rollover, a pool slot taken by another
    host, a turn switch that ended, or this eviction.

    - [Child_not_reaped]: one of them has not ended, here a child that
      outlived the eviction's reap wait. It may still write in its folders.
      A folder another of them left is said by a later call. Nothing is
      logged here; the caller says what is left.
    - [Host_folders_left]: they all ended, and these folders made for them
      ({!Runtime_acp_client.start}) stayed; the first host that left any
      names them.
    - [Closed]: they all ended with their folders removed, or none was
      started. *)

val evict_keeper_for_workspace : base_path:string -> keeper_name:string -> unit
(** Stop and remove any persistent ACP child processes owned by [keeper_name]
    and clear any armed ACP rollover marker under [base_path] so no marker
    lingers after keeper teardown/purge. A host of the Keeper that has not
    ended is logged. *)

val evict_all : unit -> unit
(** Stop and remove every persistent ACP child process in the pool (used during
    server shutdown and root-switch teardown). Safe to call multiple times. *)

type history_update
(** Replay material from one completed candidate. The adapter settles its
    vendor session separately. *)

val publish_accepted_history :
  update:history_update option -> ('a, 'error) result -> unit
(** Commit the staged history only when the host accepted the result and
    settled its result receipts. [None] means the candidate staged no row.
    Ordinary publication failures are reported without changing the accepted
    outcome. Reserved exceptions and Keeper interrupts propagate. *)

val run :
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?on_guidance_prepared:(unit -> (unit, Agent_core.Error.t) result) ->
  ?on_official_execution_ready:(unit -> (unit, Agent_core.Error.t) result) ->
  input_limit:Llm_provider.Input_budget.t ->
  (* The declared [max-context] of the runtime this attempt runs on
     ({!Keeper_turn_driver_try_provider.input_limit_of_runtime}). *)
  input_source:Keeper_request_source.t ->
  keeper_turn_ref:Ids.Turn_ref.t option ->
  (* Only owned Keeper turns use this reference to publish canonical history. *)
  input_speaker:Keeper_input_speaker.t option ->
  (* Who said the turn's input, kept with its canonical history row; [None]
     when the input carried no readable speaker. *)
  on_history_ready:(history_update -> unit) ->
  media_store:Agent_core.History.media_store ->
  ?argument_source:Keeper_official_client_host.argument_source ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?fork_history:Keeper_request_tool_access.fork_history ->
  ?official_task_reference:Keeper_official_task_reference.t ->
  ?composed_context:(unit -> Keeper_official_client_host.composed_context option) ->
  accepts_image_input:bool ->
  ?required_native_posture:Runtime_native_tools.posture ->
  ?official_client_continuation:Keeper_semantic_execution.official_client_checkpoint ->
  runtime_id:string ->
  host:Runtime_account_access.host_account ->
  configured_reasoning_effort:Llm_provider.Reasoning_effort.t option ->
  keeper_name:string ->
  ?keeper_turn_id:int ->
  pre_tool_rejects:Keeper_official_client_host.rejected_tool_call list ref ->
  base_path:string ->
  outbox_viewer:Keeper_client_tool_outbox.viewer ->
  read_retained_media:Keeper_client_tool_outbox.media_reader option ->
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
  ?on_carried_front:
    (Keeper_official_client_host.carried_start_front ->
     transmitted_bytes:int ->
     sends_from:Keeper_request_start.start ->
     unit) ->
  turn_start:Keeper_carried_front.turn_start ->
  history_front:Keeper_turn_history.front ->
  ?on_official_client_tool_boundary:
    (tool_name:string ->
     (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result) ->
  ?on_official_client_result_handoff:
    (invocation:Agent_core.Tool_contract.Invocation.t -> content:string -> unit) ->
  ?on_native_tool_completion:
    (block_index:int ->
     tool_call_id:string option ->
     Runtime_native_tools.completion ->
     unit) ->
  ?on_native_action:
    (official_turn:int ->
     identity:Runtime_native_tools.action_identity ->
     tool_name:string ->
     unit) ->
  ?on_usage_report:(Keeper_client_usage_report.t -> unit) ->
  ?on_tool_execution:
    (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit) ->
  event_bus:Agent_core.Event_bus.t option ->
  raw_trace:Agent_core.Raw_trace.t option ->
  on_event:(Agent_core.Types.sse_event -> unit) option ->
  effect_cell:Keeper_official_client_attempt.Effect_cell.t ->
  (* This attempt's reading, shared with a caller that shows the text of
     [on_event] to a reader and reports that. *)
  config:Runtime_execution.acp_client ->
  unit ->
  Keeper_official_client_attempt.outcome

module For_testing : sig
  (** What a Keeper lane passes {!Runtime_acp_client.start} as
      [on_host_event] for a host it starts under [keeper_name]: the record
      {!evict_keeper} reads. *)
  val observe_host : keeper_name:string -> Runtime_acp_client.host_event -> unit

  val prepare_history_update :
    keepers_dir:string ->
    keeper_name:string ->
    runtime_id:string ->
    turn_ref:Ids.Turn_ref.t ->
    user_input:string ->
    input_speaker:Keeper_input_speaker.t option ->
    tool_calls_json:Yojson.Safe.t ->
    assistant_output:string ->
    usage_json:Yojson.Safe.t ->
    created_at:float ->
    after_append:(unit -> unit) ->
    history_update

  val acp_error_to_core_error
    :  ?response_clock:Keeper_official_client_attempt.Response_clock.t
    -> Runtime_acp_client.error
    -> Agent_core.Error.t
  (** A quota the host dates also records that moment on [response_clock]. *)

  val should_evict_persistent_child_on_error : Runtime_acp_client.error -> bool

  val native_cwd_of_posture
    :  config_dir:string option
    -> temp_dir:string
    -> base_path:string
    -> keeper_name:string
    -> sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile option
    -> driver:Runtime_acp_client.driver
    -> posture_source:Runtime_native_tools.posture_source
    -> Runtime_native_tools.posture
    -> (Keeper_acp_pool.host_cwd, Agent_core.Error.t) result
  (** [Native_none] is [Isolated_per_spawn], and on [Muse_code] with a posture
      [Declared_on_disk] the [Keeper_folder]
      {!Keeper_native_cwd.muse_empty_workspace} gives.
      [Native_read] and [Native_full] are the [Keeper_folder]
      {!Keeper_native_cwd.resolve} gives for [Acp]. *)

  val declared_skills_dirs
    :  config_dir:string option
    -> base_path:string
    -> Runtime_execution.acp_client
    -> (string list, Agent_core.Error.t) result
  (** The [skills-dirs] that exist, sorted once each. Error when one sits
      inside [<base-path>/.masc] or [config_dir], or holds one of them. *)

  val session_failure_of_acp_error
    :  Runtime_acp_client.error
    -> Keeper_official_client_session_store.failure

  val classify_prompt_error
    :  ?response_clock:Keeper_official_client_attempt.Response_clock.t
    -> is_gate_continuation:bool
    -> activity_observed:bool
    -> Runtime_acp_client.error
    -> Keeper_official_client_session_store.failure * Agent_core.Error.t

  val api_usage_of_acp_usage
    :  driver:Runtime_acp_client.driver
    -> Runtime_acp_client.usage
    -> Agent_core.Types.api_usage

  val usage_is_nonzero : Agent_core.Types.api_usage -> bool

  val effective_context_used : Runtime_acp_client.usage -> int option

  val held_context_of_usage
    :  Runtime_acp_client.usage
    -> Runtime_observation.request_context option

  val stop_reason_of_acp_stop_reason
    :  Runtime_acp_client.stop_reason
    -> Agent_core.Types.stop_reason

  val effective_context_limit_tokens
    :  context_size:int option
    -> input_limit:Llm_provider.Input_budget.t
    -> int

  (** [Some (used_tokens, limit_tokens)] when the agent's own count reached
      [threshold] of the smaller of its reported window and the declared limit.
      [None] for [threshold] is
      {!Env_config_runtime.Official_clients.context_rollover_threshold}. *)
  val rollover_of_usage
    :  context_used:int option
    -> context_size:int option
    -> input_limit:Llm_provider.Input_budget.t
    -> threshold:float option
    -> (int * int) option

  val should_fence_tool_call_started
    :  ?server_isolation:Runtime_acp_client.mcp_server_isolation
    -> native_posture:Runtime_native_tools.posture
    -> mcp_server_name:string
    -> allowed_tool_names:string list
    -> Runtime_acp_client.tool_call_identity
    -> bool

  val process_config_sha256
    :  native_posture:Runtime_native_tools.posture
    -> skills_dirs:string list
    -> agent_compaction:Runtime_acp_client.agent_compaction option
    -> Runtime_execution.acp_client
    -> string

  (** The rollover a turn missed because its count came after the prompt's
      response: [Some (used_tokens, limit_tokens)] when the session's newest
      count reached [threshold], as in {!rollover_of_usage}, never for a Gate
      continuation. *)
  val rollover_before_resume
    :  is_gate_continuation:bool
    -> threshold:float option
    -> input_limit:Llm_provider.Input_budget.t
    -> Runtime_acp_client.session_context option
    -> (int * int) option
  val record_rollover_marker
    :  base_path:string
    -> keeper_id:string
    -> runtime_id:string
    -> session_id:string
    -> unit

  val rollover_marker_matches
    :  base_path:string
    -> keeper_id:string
    -> runtime_id:string
    -> session_id:string
    -> bool

  val clear_rollover_marker : base_path:string -> keeper_id:string -> unit

  val split_older_for_rollover
    :  ?keep_ratio:float
    -> Agent_core.Types.message list
    -> Agent_core.Types.message list * int

  (** The list both ACP producers compact, picked by what a fresh session
      after a rollover or an overflow retry starts from. *)
  type next_start

  (** Why no epoch committed. *)
  type compaction_refusal =
    | Store_failed of Keeper_compaction.store_error
    | Earlier_history_unread of Keeper_checkpoint_store.before_base_error

  (** The handoff list, kept to its most recent atoms, when a summary applies,
      when its rows reach back to the first atom of the history, or when the
      history has no atom. Else the history through the last atom before the
      first atom whose turn has a row under its id, then the handoff list kept
      to its most recent atoms; or all of the history, with every row left
      whole, when no turn of it has a row under its id: nothing tells which
      turns those rows are. When the canonical turn store cannot be read, the
      history kept to its most recent atoms, which the start sends while the
      store stays unreadable.

      The history is [initial_messages] with the stored messages before
      [history_front], which are read only when the answer needs the history.
      A summary that applies does not need it. [Error] when they cannot be
      read, or when the compaction store cannot be, which the compaction would
      hit too. *)
  val next_start_list
    :  keepers_dir:string
    -> keeper_id:string
    -> history_front:Keeper_turn_history.front
    -> initial_messages:Agent_core.Types.message list
    -> (next_start, compaction_refusal) result

  (** What compacting the list the next fresh session starts from did. *)
  type start_compaction =
    | Start_compacted  (** That list is compacted as far as a compaction takes it. *)
    | Nothing_new  (** No epoch committed. *)
    | Rows_kept_whole
        (** The history before the rows was summarized, but no row was
            compacted after it: the handoff list could not be read or
            compacted. *)
    | History_cleared
        (** The history before the rows was summarized, and the history was
            cleared before the handoff list was read. *)

  (** Whether an overflow retry counts its run compacted and compacts nothing
      more in it: when the start's list is compacted as far as it goes, and
      after a clear, since the run's history is from before the clear. *)
  val run_compacted : start_compaction -> bool

  (** The step after the summary of the history before the rows committed:
      compact the handoff list read after that commit ([handoff]), or keep
      every row and log why when it cannot be read or its compaction fails.
      [History_cleared] when the summary does not apply. *)
  val compact_rows_after_summary
    :  ?keep_ratio:float
    -> keepers_dir:string
    -> keeper_id:string
    -> trigger:Keeper_compaction.compaction_trigger
    -> ( Keeper_canonical_turn_store.handoff_context
         , Keeper_canonical_turn_store.store_error )
         result
    -> start_compaction

  val compact_for_rollover
    :  keepers_dir:string
    -> keeper_id:string
    -> used_tokens:int
    -> limit_tokens:int
    -> initial_messages:Agent_core.Types.message list
    -> unit

  val prefer_handoff_for_start
    :  planned_fresh_rollover:bool
    -> force_fresh_retry:bool
    -> bool

  val start_unless_stopped
    :  stop:unit Eio.Promise.t
    -> (unit -> (Runtime_acp_client.t, Runtime_acp_client.error) result)
    -> (Runtime_acp_client.t, Runtime_acp_client.error) result

  val compact_once_for_overflow
    :  already_compacted:bool ref
    -> keepers_dir:string
    -> keeper_id:string
    -> input_limit:Llm_provider.Input_budget.t
    -> previous_capacity:int
    -> refused_sent_bytes:int option
    -> capacity:int
    -> initial_messages:Agent_core.Types.message list
    -> unit

  val overflow_trigger
    :  input_limit:Llm_provider.Input_budget.t
    -> previous_capacity:int
    -> refused_sent_bytes:int option
    -> capacity:int
    -> Keeper_compaction.compaction_trigger

  val project_stream_for_testing
    :  ?server_isolation:Runtime_acp_client.mcp_server_isolation
    -> ?official_turn:int
    -> ?position:Keeper_usage_resolution.cumulative_position
    -> ?on_effect_attempted:(unit -> unit)
    -> ?on_native_action:
         (official_turn:int
          -> identity:Runtime_native_tools.action_identity
          -> tool_name:string
          -> unit)
    -> ?on_native_tool_completion:
         (block_index:int
          -> tool_call_id:string option
          -> Runtime_native_tools.completion
          -> unit)
    -> ?on_usage_report:(Keeper_client_usage_report.t -> unit)
    -> ?on_tool_execution:
         (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit)
    -> ?on_event:(Agent_core.Types.sse_event -> unit)
    -> driver:Runtime_acp_client.driver
    -> mcp_server_name:string
    -> model:string
    -> session_id:string
    -> turn_count:int
    -> native_posture:Runtime_native_tools.posture
    -> allowed_tool_names:string list
    -> unit
    -> (Runtime_acp_client.stream_event -> unit)
       * (call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool)
       * (call_id:string -> unit)
       * (stop_reason:Agent_core.Types.stop_reason
          -> usage:Agent_core.Types.api_usage option
          -> unit)
       * (unit -> Yojson.Safe.t)

  (** The digest also carries a profile masc writes for the host: a Kimi Code
      [Native_none] host's {!Runtime_kimi_agent_profile.surface_revision}. *)
  val reconcile_prepared_tools
    :  ?account_home:string
    -> ?continuation:Keeper_semantic_execution.official_client_checkpoint
    -> driver:Runtime_acp_client.driver
    -> native_posture:Runtime_native_tools.posture
    -> claim_plan:Keeper_official_client_session_store.claim_plan
    -> Keeper_official_client_host.prepared_turn
    -> (Keeper_official_client_session_store.claim_plan * string, Agent_core.Error.t) result

  val start_mcp_bridge_for_specs
    :  driver:Runtime_acp_client.driver
    -> keeper_name:string
    -> sw:Eio.Switch.t
    -> env:Eio_unix.Stdenv.base
    -> pinned_tool_specs:Yojson.Safe.t list
    -> Runtime_official_client_mcp_http.t

  val native_posture_note
    :  driver:Runtime_acp_client.driver
    -> Runtime_native_tools.posture
    -> (string list, string) result

  val run_serialized_turn
    :  mutex:Eio.Mutex.t
    -> on_holder_exception:(unit -> unit)
    -> (unit -> ('a, Agent_core.Error.t) result)
    -> ('a, Agent_core.Error.t) result
end
