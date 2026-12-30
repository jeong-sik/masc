(** Keeper_turn_driver_wrappers — convenience wrappers around
    {!Keeper_turn_driver.run_named}. *)


(** {1 MASC tool bridging} *)

val run_named_with_masc_tools :
  runtime_id:string ->
  ?keeper_name:string ->
  walk_owner:Keeper_walk_owner.walk_owner ->
  input_source:Keeper_request_source.t ->
  goal:string ->
  ?goal_blocks:Agent_core.Types.content_block list ->
  base_path:string ->
  media_store:Agent_core.History.media_store ->
  system_prompt:string ->
  ?tool_requirement:Keeper_required_tools.t ->
  ?required_native_posture:Runtime_native_tools.posture ->
  ?tool_result_projection:Tool_output.model_projection ->
  ?on_selected_runtime:(string -> unit) ->
  ?on_runtime_attempt:(Keeper_turn_driver.runtime_attempt -> unit) ->
  ?on_request_execution_ready:(runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) ->
  masc_tools:Masc_domain.tool_schema list ->
  dispatch:(name:string -> args:Yojson.Safe.t -> Tool_result.result) ->
  raw_trace:Agent_core.Raw_trace.t option ->
  ?on_yield:(unit -> unit) ->
  ?on_resume:(unit -> unit) ->
  ?cache_system_prompt:bool ->
  ?attempt_continuation:
    (dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> Runtime_attempt_dispatch.continuation) ->
  ?on_runtime_attempt_error:
    (runtime_id:string ->
    attempt:int ->
    dispatch:Keeper_attempt_dispatch.t ->
    Agent_core.Error.t ->
    unit) ->
  ?on_runtime_input_error:
    (runtime_id:string ->
    attempt:int ->
    dispatch:Keeper_attempt_dispatch.t ->
    Agent_core.Error.t ->
    unit) ->
  ?context:Agent_core.Context.t ->
  ?output_contract:Keeper_turn_driver.output_contract ->
  ?provider_config_transform:
    (Llm_provider.Provider_config.t ->
    (Llm_provider.Provider_config.t, Agent_core.Error.t) result) ->
  ?sw:Eio.Switch.t ->
  ?net:Eio_context.eio_net ->
  unit ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** [run_named] variant that bridges MASC tool schemas into AGENT_CORE tools
    via {!Tool_bridge.agent_core_tool_of_masc}. [keeper_name] preserves per-Keeper
    lane ownership in runtime manifests and metrics; the default retains
    compatibility for non-Keeper callers. [on_runtime_attempt_error] forwards
    the typed per-candidate observation from {!Keeper_turn_driver.run_named}
    without changing its terminal result. [on_runtime_input_error] reports
    the turn input's dispatch for that failure. [attempt_continuation] separately
    forwards typed request-owner retry admission to the actual runtime walk.

    [tool_requirement] and [required_native_posture] preserve the caller's
    invocation authority through candidate admission. A required native posture
    is never replaced by the runtime's ordinary degraded posture.

    [tool_result_projection] preserves a bounded caller-owned inline policy.
    [on_runtime_attempt] marks entry into a candidate before any input
    may be sent. It is not proof of dispatch. [on_selected_runtime] observes the actual winning runtime before the
    wrapper returns its run result, including when a declared lane was used.

    [goal_blocks] replaces the [goal] string as the turn input when present
    (same contract as {!Keeper_turn_driver.run_named}): the caller puts the
    prompt itself in a [Text] block first, then any media blocks.

    [cache_system_prompt] defaults to [false] (1-shot safe) and forwards
    directly to {!Keeper_turn_driver.run_named}. Multi-turn tool-calling
    reviewers pass [~cache_system_prompt:true] explicitly so provider prompt
    caching stays active across tool rounds. *)
