(** AGENT_CORE bridge, relay, inference, and context metric-name constants.

    Included by {!Otel_metric_store} so existing callers keep using
    [Otel_metric_store.metric_*] bindings unchanged. *)

(** Labelled [caller]. Counts genuine inner [Eio.Time.Timeout] observations;
    MASC does not fabricate a bridge budget label. *)
val metric_agent_core_bridge_timeout : string

(** Labelled [caller, bucket]. [bucket] is a shared wall-clock class when a
    domain-local clock exists, or [wall_unavailable] otherwise. *)
val metric_agent_core_bridge_cancel : string

val metric_agent_core_sse_relay_retries : string
val metric_agent_core_sse_relay_drops : string

val metric_agent_core_sse_relay_queue_depth : string

(** Histogram populated from AGENT_CORE [InferenceTelemetry.prompt_ms] and
    [prompt_tokens]. *)
val metric_agent_core_inference_prompt_tok_per_sec : string

(** Histogram populated from AGENT_CORE [InferenceTelemetry.decode_tok_s] or
    [decode_ms] plus [completion_tokens]. *)
val metric_agent_core_inference_decode_tok_per_sec : string

(** Histogram populated from [AgentCompleted] [usage.cost_usd].
    Labelled [provider]. *)
val metric_agent_core_inference_cost_usd : string
