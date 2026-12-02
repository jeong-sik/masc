(** Core-Abstracted Unified Signal Protocol, System-1 / System-2 Cognitive
    Router, Pluggable Add-on Lane Contract, 3-Stage Judgment Pipeline, and
    External Multimodal Perception Delegation.

    Conforms strictly to [forbidden#magic_number] and
    [closed_sum_over_string] in [docs/constitution.xml]:
    - Model IDs are parsed once at the wire boundary into a closed
      [model_release] variant (no ["runtime"]/["default"] placeholder exists).
    - Slot routing, System-1 -> System-2 escalation, and Hook -> Exact -> Fusion
      judgments branch strictly on closed sum types, never numeric thresholds
      or failure-count cutoffs. *)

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

type model_release =
  | Jev_classifier_v2
  | Claude_sonnet_4_5
  | Claude_opus_4_6
  | Gemini_2_5_flash
  | Gemini_2_5_pro
  | Gpt_5_4
  | Glm_5_3_flash
  | Grok_4_7
  | Named_release of {
      vendor_slug : string;
      version_slug : string;
    }

type model_identity_error =
  | Empty_model_wire_tag
  | Opaque_placeholder_tag
  | Empty_slot_id

val model_identity_error_to_string : model_identity_error -> string
val model_release_to_string : model_release -> string

type resolved_model_identity = {
  provider_family : provider_family;
  release : model_release;
  canonical_model_id : string;
  transport : transport_protocol;
  slot_id : string;
}

val parse_model_identity :
  provider_family:provider_family ->
  wire_model_tag:string ->
  transport:transport_protocol ->
  slot_id:string ->
  (resolved_model_identity, model_identity_error) result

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

type slot_posture =
  | Slot_serving
  | Slot_resting_until of {
      release_epoch_s : int;
      reason : string;
    }
  | Slot_unavailable of string

type system1_slot = {
  slot_id : string;
  identity : resolved_model_identity;
  posture : slot_posture;
}

type decision_stakes =
  | Routine_triage
  | Structural_or_capital_commitment

type prior_system1_disposition =
  | No_prior_system1
  | System1_grounded
  | System1_needs_deliberation of string
  | System1_contradiction_flagged of string

type escalation_reason =
  | All_system1_slots_unavailable
  | High_stakes_capital_or_constitution
  | System1_requested_deliberation of string
  | Ambiguous_contradiction_detected of string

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

val transition_slot_posture :
  posture:slot_posture ->
  system1_slot ->
  system1_slot

val select_cognitive_route :
  slots:system1_slot list ->
  stakes:decision_stakes ->
  prior_system1:prior_system1_disposition ->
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
  | Exact_grounded of {
      schema_id : string;
      value : Yojson.Safe.t;
    }
  | Exact_ambiguous of {
      schema_id : string;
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
