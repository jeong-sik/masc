(** Keeper_hooks_agent_core_types — pure type definitions and helpers extracted
    from Keeper_hooks_agent_core (2762 LoC godfile).

    Holds the cost_status verdict ADT + its pure label/reason converters.
    State-touching keeper_hooks_agent_core operations remain in Keeper_hooks_agent_core.
    Re-included by Keeper_hooks_agent_core so existing callers continue to use
    [Keeper_hooks_agent_core.cost_status] etc. unchanged. *)

(** Otel_metric_store + JSON label-key string constants used across
    keeper_hooks_agent_core.ml call sites. *)
val label_keeper : string
val label_callback : string
val label_tool : string
val label_source : string
val label_alias : string
val label_shape : string
val label_model : string
val label_provider : string
val label_status : string
val label_site : string
val label_reason : string
val label_outcome : string
val label_stop_reason : string
val label_keeper_name : string

(** JSON field-key string constants used across keeper_hooks_agent_core.ml. *)
val key_input_tokens : string
val key_output_tokens : string
val key_cost_usd : string
val key_cost_status : string
val key_cost_status_reason : string
val key_cost_usd_source : string
val key_provider : string
val key_type : string
val key_turn : string
val key_model_used : string
val key_tool_calls_made : string
val key_total_turns : string
val key_keeper_turn_id : string
val key_ts_unix : string
val key_name : string
val key_cache_read_tokens : string
val key_cache_creation_tokens : string
val key_cache_n : string
val key_prompt_n : string

(** Callback name labels used as Otel_metric_store + log identifiers. *)
val callback_label_post_tool_log_write : string
val callback_label_on_tool_executed : string
val callback_label_on_error : string
val callback_label_on_tool_error : string

type charge = private Valid_charge of float | Missing_charge | Invalid_charge

val charge : float option -> charge
(** Only a finite nonnegative amount is a reported charge, including zero. *)

type cost_status =
  | Cost_reported
      (** The usage record carried a cost, zero included: a free model, a
          subscription call inside its limits and a zero catalog price give
          [0.0]. *)
  | Cost_no_tokens        (** Usage carried zero tokens and no positive cost. *)
  | Cost_usage_missing    (** AGENT_CORE returned no usage record. *)
  | Cost_agent_core_cost_unreported
      (** Usage without a valid charge. [pricing_issues] retains failed estimates and invalid charges. *)
(** Per-event cost-ledger verdict. *)

val cost_status_to_string : cost_status -> string
(** Stable wire string for [cost_status]. *)

val cost_status_reason : cost_status -> string
(** Human-readable explanation for an operator log. *)

val cost_status_for_event :
  usage_missing:bool -> pricing_issues:Agent_core.Types.pricing_issue list ->
  usage:Agent_core.Types.api_usage -> cost_status
(** Cache creation and cache reads also count as token usage.
    [usage.cost_usd] is the cost the usage record carried: [Some 0.0] is a cost of
    zero, [None] is no cost field. A failed estimate does not establish
    a zero bill even if all integer counters are zero. *)

(** Internal: cost-status wire labels exposed for keeper_hooks_agent_core's
    [classify_cost_usd_source] which composes a string verdict separately
    from [cost_status_to_string]. *)
val cost_label_usage_missing : string
val cost_label_agent_core_cost_unreported : string

val inference_telemetry_to_runtime_json :
  Agent_core.Types.inference_telemetry -> Yojson.Safe.t
(** JSON projection for keeper-facing persistence/API surfaces.  Concrete
    provider/model identity is collapsed before leaving the AGENT_CORE boundary. *)

val context_max_of_telemetry :
  Agent_core.Types.inference_telemetry option -> int option
(** Provider-reported context window max, or [None] when telemetry omits it or
    reports a non-positive window. *)

type thinking_log_summary =
  { thinking_present : bool
  ; thinking_blocks : int
  ; thinking_bytes : int
  ; thinking_codepoints : int option
  ; redacted_thinking_blocks : int
  ; thinking_kind : string
  }
(** Counts cover the non-redacted content and detail text. Code points are
    unavailable for malformed UTF-8. No payloads are included. *)

val thinking_of_shape : Agent_core.Response_shape.t -> thinking_log_summary
(** Reuse an existing measurement when reporting the rest of the shape. *)

val summarize_thinking_blocks :
  Agent_core.Llm_provider.Types.content_block list -> thinking_log_summary
(** Summarize thinking block presence for logs/metrics without exposing raw
    thinking content. *)

(** {1 Keeper log lines}

    The per-turn summary and the tool_call receipt, rendered as text. A field
    the lane did not report is absent, not a placeholder. *)

type turn_log_fields =
  { turn : int
  ; total_turns : int
  ; runtime_lane : string
  ; tokens : int
  ; context_window : int option
  ; wall_tok_s : float option
  ; prompt_tok_s : float option
  ; decode_tok_s : float option
  ; cache_n : int option
  ; prompt_n : int option
  ; latency_ms : int option
  ; thinking : thinking_log_summary
  }

val turn_log_line : turn_log_fields -> string
(** [turn=… total_turns=… runtime_lane=… tokens=… thinking_kind=…] with the
    optional counters only when present; the thinking counters only when
    [thinking_present], and [redacted_thinking_blocks] only when non-zero. *)

type tool_call_log_fields =
  { tool : string
  ; source : string option
  ; params : string
  ; input_shape : string
  ; outcome : string
  ; out_len : int
  ; failed_params : string option
  ; error_preview : string option
  }

val tool_call_log_line : keeper_name:string -> tool_call_log_fields -> string
(** [keeper:<name> tool_call tool=… params=[…] input_shape=[…] outcome=…
    out_len=…], with [source] only for a tool read from a file and
    [failed_params] / [error_preview] only on the failure path. *)

val runtime_lane_label : string
(** The neutral runtime lane label used by keeper telemetry where concrete
    provider/model identity should not surface (consumed by many call sites
    in keeper_hooks_agent_core.ml). *)

val tool_outcome_label : Tool_measurement.disposition -> string
(** The metric/log label of a tool outcome; the only spelling site. *)

type tool_execution_summary = {
  tool_name : string;
  provider : string;
  outcome : Tool_measurement.disposition;
  duration_ms : float;
}
(** Per-tool-call record persisted in the keeper's trajectory. *)

val tool_execution_summary :
  tool_name:string ->
  model:string -> disposition:Tool_measurement.disposition -> duration_ms:float -> tool_execution_summary
(** Build a [tool_execution_summary] from raw turn fields. *)

val usage_has_tokens : Agent_core.Types.api_usage -> bool
(** [true] when the usage record carries a non-zero token count. *)

(** [true] when the tool writes to the shared MASC board; subject to
    extra guard rules. *)

val current_keeper_model : 'a -> string
(** Neutral runtime lane used for keeper-facing tool-call telemetry.
    Concrete provider/model identity is AGENT_CORE-owned. *)

val stop_reason_to_label : Agent_core.Types.stop_reason -> string
(** Canonical telemetry/metric label for an AGENT_CORE stop reason.  Delegates to
    AGENT_CORE so [keeper_hooks_agent_core] finish-reason fields and response metrics share
    the provider/model stop-reason SSOT. *)

val zero_usage : Agent_core.Types.api_usage
(** Internal: zero-token api_usage marker used by classify_usage_trust
    when telemetry is missing. *)

val telemetry_has_canonical_model_id :
  Agent_core.Types.inference_telemetry option -> bool
(** Internal: true when telemetry carries a non-empty canonical_model_id. *)

val canonical_model_id_of_telemetry :
  Agent_core.Types.inference_telemetry option -> string option
(** Internal: returns the canonical model id when telemetry carries a
    non-empty one, [None] otherwise. *)

val is_runtime_selector_alias : string -> bool
(** Internal: true when the trimmed model leaf equals ["auto"]. *)

val ms_per_second : float
(** Internal: 1000.0 unit-conversion constant for duration_ms. *)

val cost_source_reported_zero : string
val cost_source_computed : string
(** Internal: cost-source labels used by classify_cost_usd_source. *)
