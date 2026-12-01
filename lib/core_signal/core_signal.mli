(** Core-Abstracted Unified Signal Protocol, System-1 / System-2 Cognitive
    Router, Pluggable Add-on Lane Contract, 3-Stage Judgment Pipeline, and
    External Multimodal Perception Delegation. *)

type provider_family =
  | Anthropic
  | Openai
  | Gemini
  | Local_openai_compat
  | Official_cli_seat
  | Custom_provider of string

type transport_protocol =
  | Http_rest_sse
  | Grpc_stream
  | Acp_stdio
  | Mcp_jsonrpc
  | Cli_oneshot

type resolved_model_identity = {
  provider_family : provider_family;
  canonical_model_id : string;
  transport : transport_protocol;
  slot_id : string;
}

(** Rejects placeholder model IDs such as ["runtime"], ["default"], ["auto"],
    or ["unknown"] so cost/telemetry ledgers never record opaque attribution. *)
val validate_model_identity :
  provider_family:provider_family ->
  canonical_model_id:string ->
  transport:transport_protocol ->
  slot_id:string ->
  (resolved_model_identity, string) result

type modality_kind =
  | Modality_image
  | Modality_pdf_document
  | Modality_audio_stem
  | Modality_midi_or_alphatex
  | Modality_video_frames

type media_perception_ticket = {
  ticket_id : string;
  artifact_sha256 : string;
  modality : modality_kind;
  delegated_tool : string;
  question : string;
}

type media_observation = {
  ticket_id : string;
  artifact_sha256 : string;
  modality : modality_kind;
  interpreter_tool : string;
  structured_summary : Yojson.Safe.t;
  confidence_bps : int;
}

type stop_disposition =
  | Completed_end_turn
  | Tool_boundary_yield
  | Context_budget_reached
  | Preempted_by_interrupt
  | Provider_refusal of string

type signal_payload =
  | Cognitive_delta of {
      text : string;
      reasoning_tokens : int;
    }
  | Tool_intent of {
      call_id : string;
      tool_name : string;
      args_json : Yojson.Safe.t;
    }
  | Media_perception_request of media_perception_ticket
  | Media_perception_resolved of media_observation
  | Exact_structured_output of {
      schema_id : string;
      payload : Yojson.Safe.t;
      confidence_bps : int;
    }
  | Usage_settlement of {
      input_tokens : int;
      cached_input_tokens : int;
      output_tokens : int;
      latency_ms : int;
    }
  | Terminal_stop of stop_disposition

type envelope = {
  signal_id : string;
  turn_id : string;
  model : resolved_model_identity;
  payload : signal_payload;
}

val route_multimodal_input :
  native_modalities:modality_kind list ->
  ticket_id:string ->
  artifact_sha256:string ->
  modality:modality_kind ->
  question:string ->
  [ `Admit_native | `Delegate_external of media_perception_ticket ]

type system1_slot = {
  slot_id : string;
  identity : resolved_model_identity;
  consecutive_failures : int;
  max_failures_before_trip : int;
  healthy : bool;
}

type escalation_reason =
  | All_system1_slots_tripped
  | High_stakes_capital_or_constitution
  | Low_system1_confidence of {
      observed_bps : int;
      threshold_bps : int;
    }
  | Ambiguous_contradiction_detected

type cognitive_route =
  | Route_system1_fast of {
      chosen_slot : system1_slot;
      fallback_depth : int;
    }
  | Escalate_system2_deliberation of {
      reason : escalation_reason;
      panel_size : int;
    }
  | Degraded_deterministic_heuristic of {
      reason : string;
    }

val record_slot_outcome :
  succeeded:bool ->
  system1_slot ->
  system1_slot

val select_cognitive_route :
  slots:system1_slot list ->
  high_stakes:bool ->
  contradiction_detected:bool ->
  prior_system1_confidence_bps:int option ->
  confidence_threshold_bps:int ->
  system2_available:bool ->
  panel_size:int ->
  cognitive_route

type hook_outcome =
  | Hook_pass
  | Hook_reject of {
      rule_id : string;
      detail : string;
    }
  | Hook_require_exact

type exact_outcome =
  | Exact_accepted of {
      schema_id : string;
      confidence_bps : int;
      value : Yojson.Safe.t;
    }
  | Exact_uncertain of {
      schema_id : string;
      confidence_bps : int;
      reason : string;
    }
  | Exact_schema_violation of string

type fusion_outcome =
  | Fusion_consensus of {
      yes_votes : int;
      total_votes : int;
      synthesis : string;
    }
  | Fusion_vetoed of {
      dissent_summary : string;
    }

type judgment_verdict =
  | Verdict_approved of {
      stage_reached : string;
      evidence : Yojson.Safe.t;
    }
  | Verdict_rejected of {
      stage_reached : string;
      reason : string;
    }
  | Verdict_escalate_system2 of {
      reason : string;
    }

val evaluate_judgment_pipeline :
  min_exact_confidence_bps:int ->
  hook:hook_outcome ->
  exact:exact_outcome option ->
  fusion:fusion_outcome option ->
  judgment_verdict

type addon_capability =
  | Addon_observe
  | Addon_act
  | Addon_exact_judge
  | Addon_media_decoder
  | Addon_music_dsp

type addon_lane_manifest = {
  lane_id : string;
  protocol_version : int;
  transport : transport_protocol;
  capabilities : addon_capability list;
  input_schema_id : string;
  output_schema_id : string;
}

val validate_addon_lane_manifest :
  addon_lane_manifest ->
  (addon_lane_manifest, string) result

val envelope_to_yojson : envelope -> Yojson.Safe.t
val cognitive_route_to_yojson : cognitive_route -> Yojson.Safe.t
val judgment_verdict_to_yojson : judgment_verdict -> Yojson.Safe.t
val addon_lane_manifest_to_yojson : addon_lane_manifest -> Yojson.Safe.t
