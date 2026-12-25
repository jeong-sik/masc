(** Runs one lane candidate whose runtime is an official client: Codex, an ACP
    host or Claude Code.

    The three clients keep their own session and assemble their own request, so
    they take the same turn and end the same way: masc accepts the answer,
    settles the tool results it carried, and records what the client reported.
    Only the account they start on and a few signals differ. *)

(** What every candidate of the turn is asked. *)
type turn =
  { keeper_name : string
  ; base_path : string
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; input_source : Keeper_request_source.t
  ; keeper_turn_ref : Ids.Turn_ref.t option
  ; keeper_turn_id : int option
  ; goal : string
  ; goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; history_front : Keeper_turn_history.front
  ; model_input_projection : Keeper_history_projection.t option
  ; composed_context : (unit -> Keeper_official_client_host.composed_context option) option
  ; continuation_channel : Keeper_continuation_channel.t option
  ; client_continuation : Keeper_semantic_execution.official_client_checkpoint option
  ; task_reference : Keeper_official_task_reference.t option
  ; fork_history : Keeper_request_tool_access.fork_history option
  ; required_native_posture : Runtime_native_tools.posture option
  ; pre_tool_rejects : Keeper_official_client_host.rejected_tool_call list ref
  ; media_store : Agent_core.History.media_store
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; event_bus : Agent_core.Event_bus.t option
  ; raw_trace : Agent_core.Raw_trace.t option
  ; transforms_provider_config : bool
        (** The turn rewrites a provider's request settings, which an official
            client does not take: each candidate is refused. *)
  ; accept : Agent_core.Types.api_response -> bool
  ; terminal_effect_state : unit -> Keeper_tools_agent_core.terminal_effect_state
  ; carried_front_seed : Keeper_carried_front.seed_reader
  ; librarian_front : unit -> Keeper_turn_continuity.continuity
  ; turn_start : unit -> Keeper_carried_front.turn_start
  ; record_start :
      Keeper_official_client_host.carried_start_front ->
      transmitted_bytes:int ->
      sends_from:Keeper_request_start.start ->
      unit
  ; emit_runtime_manifest :
      ?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit
  ; consume_deferred_lane : unit -> unit
  ; on_checkpoint_prepared : (unit -> (unit, Agent_core.Error.t) result) option
  ; on_request_execution_ready :
      (runtime_id:string ->
       execution:Types_core.verifier_execution_reference ->
       (unit, string) result)
        option
  ; on_request_attribution :
      (runtime_id:string ->
       tools:Agent_core.Tool.t list ->
       transmitted:Keeper_official_client_host.transmitted_model_input ->
       unit)
        option
  ; on_runtime_observation : (Runtime_observation.runtime_observation -> unit) option
  ; on_window :
      (measurement:Turn_record.model_input_measurement ->
       Runtime_model_input_tail_window.window_observation ->
       unit)
        option
  ; on_response : (Turn_record.response_observed_model_input -> unit) option
  ; on_refused : (Turn_record.refused_model_input -> unit) option
  ; on_memory_capacity_refusal : Keeper_memory_delivery_reprojection.t option
  ; on_tool_boundary :
      (tool_name:string ->
       (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result)
        option
  ; on_tool_execution :
      (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit)
        option
  ; on_result_handoff :
      (runtime_id:string ->
       invocation:Agent_core.Tool_contract.Invocation.t ->
       content:string ->
       unit)
        option
  ; on_native_action :
      (runtime_id:string ->
       official_turn:int ->
       identity:Runtime_native_tools.action_identity ->
       tool_name:string ->
       unit)
        option
  ; on_native_tool_progress :
      (block_index:int ->
       tool_call_id:string option ->
       Runtime_native_tools.progress ->
       unit)
        option
  ; on_native_tool_completion :
      (block_index:int ->
       tool_call_id:string option ->
       Runtime_native_tools.completion ->
       unit)
        option
  ; on_usage_report : (Keeper_client_usage_report.t -> unit) option
  ; on_provider_retry :
      (attempt:Runtime_native_tasks.attempt -> Runtime_claude_api_retry.t -> unit) option
  ; on_child_content_observation :
      (attempt:Runtime_native_tasks.attempt ->
       Keeper_claude_task_binding.child_observation ->
       unit)
        option
  ; on_native_task_observation :
      (attempt:Runtime_native_tasks.attempt -> Keeper_claude_task_binding.bound -> unit)
        option
  }

(** The candidate, with the input and the tools shaped for its runtime. *)
type candidate =
  { runtime : Runtime_instance.t
  ; routing_run_id : string
  ; lane_attempt_index : int
  ; has_remaining_candidates : bool
        (** Whether to try a busy account at once instead of waiting for it. *)
  ; accepts_image_input : bool
  ; tools : Agent_core.Tool.t list
  ; loading_plan : Keeper_official_client_host.loading_plan
  ; hooks : Agent_core.Hooks.hooks option
  ; goal_blocks : Agent_core.Types.content_block list option
  ; initial_messages : Agent_core.Types.message list
  ; argument_source : Keeper_official_client_host.argument_source option
  ; holds_agent_core_checkpoint : bool
        (** Its payload is not replayed. The client's own session store says
            whether the turn starts or resumes. *)
  ; on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_cell : Keeper_official_client_attempt.Effect_cell.t
  }

type finished =
  { result : (Runtime_agent.run_result, Agent_core.Error.t) result
  ; settled_session : Keeper_official_client_session_store.t option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  ; dispatch : Keeper_attempt_dispatch.t
  ; returned_at : float
        (** When the client answered, before masc judged the answer. *)
  ; quota_reset_at : float option
  }

val run_codex : Runtime_execution.codex_app_server -> turn -> candidate -> finished
val run_acp : Runtime_execution.acp_client -> turn -> candidate -> finished
val run_claude_code : Runtime_execution.claude_code -> turn -> candidate -> finished

val observation :
  keeper_name:string ->
  ?turn_id:int ->
  runtime_id:string ->
  prompt_sent_at:float option ->
  ?failed_execution:Runtime_observation.runtime_observation ->
  execution_result:(Runtime_agent.run_result, Agent_core.Error.t) result ->
  (Runtime_agent.run_result, Agent_core.Error.t) result ->
  Runtime_observation.runtime_observation option
(** What the turn records about the client's run. A run that succeeded keeps its
    identity whether masc accepts or rejects its answer, and so does a failed
    one the client measured. A failure without that evidence is recorded as a
    gap once the prompt was sent, and not at all before. *)

val apply_accept :
  runtime_id:string ->
  accept:(Agent_core.Types.api_response -> bool) ->
  terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
  Runtime_agent.run_result ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Asks [accept] about the answer, except that a turn completed by its
    terminal effect needs no text. *)
