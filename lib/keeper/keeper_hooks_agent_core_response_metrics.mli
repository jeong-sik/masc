(** Response, usage-trust, and inference metric helpers for [Keeper_hooks_agent_core]. *)

val record_tool_use_failure : keeper_name:string -> tool_name:string -> unit

val record_callback_failure : keeper_name:string -> callback:string -> unit
(** Count one hook callback that raised. [callback] is a [callback_label_*] of
    {!Keeper_hooks_agent_core_types}. *)

val resolve_after_turn_model
  :  keeper_name:string
  -> response:Agent_core.Types.api_response
  -> string

val record_response_content_quality_metric
  :  keeper_name:string
  -> Agent_core.Types.api_response
  -> unit

val classify_usage_trust
  :  ?usage:Agent_core.Types.api_usage
  -> unit
  -> Keeper_usage_trust.t

val record_usage_anomaly_metrics
  :  keeper_name:string -> Keeper_usage_trust.t -> unit

val record_keeper_tool_duration_metric
  :  keeper_name:string
  -> Keeper_hooks_agent_core_types.tool_execution_summary
  -> unit

val record_llm_tok_s_metrics
  :  telemetry:Agent_core.Types.inference_telemetry option
  -> unit

val record_llm_inference_latency_metric
  :  telemetry:Agent_core.Types.inference_telemetry option
  -> unit

val wall_tokens_per_second
  :  usage_missing:bool
  -> output_tokens:int
  -> telemetry:Agent_core.Types.inference_telemetry option
  -> float option
