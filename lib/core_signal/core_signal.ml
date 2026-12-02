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

let model_identity_error_to_string = function
  | Empty_model_wire_tag -> "wire_model_tag must not be empty"
  | Opaque_placeholder_tag ->
      "opaque sentinel wire tag rejected at decode boundary; bind a concrete model release"
  | Empty_slot_id -> "slot_id must not be empty"

let model_release_to_string = function
  | Jev_classifier_v2 -> "jev-classifier-v2"
  | Claude_sonnet_4_5 -> "claude-sonnet-4-5"
  | Claude_opus_4_6 -> "claude-opus-4-6"
  | Gemini_2_5_flash -> "gemini-2.5-flash"
  | Gemini_2_5_pro -> "gemini-2.5-pro"
  | Gpt_5_4 -> "gpt-5.4"
  | Glm_5_3_flash -> "glm-5.3-flash"
  | Grok_4_7 -> "grok-4.7"
  | Named_release { vendor_slug; version_slug } ->
      vendor_slug ^ "-" ^ version_slug

type resolved_model_identity = {
  provider_family : provider_family;
  release : model_release;
  canonical_model_id : string;
  transport : transport_protocol;
  slot_id : string;
}

(* Boundary wire parser: converts external wire text into a closed [model_release]
   variant. Single-word generic placeholders ("runtime", "default", "auto",
   "unknown", "none", "unspecified") fail to decode into any [model_release]
   constructor because concrete releases either match a known family constructor
   or carry a hyphen/slash-qualified [vendor_slug + version_slug] pair. *)
let decode_model_release_boundary raw :
    (model_release, model_identity_error) result =
  let trimmed = String.trim raw in
  if String.length trimmed = 0 then Error Empty_model_wire_tag
  else
    match String.lowercase_ascii trimmed with
    | "jev-classifier-v2" -> Ok Jev_classifier_v2
    | "claude-sonnet-4-5" | "claude-sonnet-4-5-20250929" -> Ok Claude_sonnet_4_5
    | "claude-opus-4-6" -> Ok Claude_opus_4_6
    | "gemini-2.5-flash" -> Ok Gemini_2_5_flash
    | "gemini-2.5-pro" -> Ok Gemini_2_5_pro
    | "gpt-5.4" -> Ok Gpt_5_4
    | "glm-5.3-flash" -> Ok Glm_5_3_flash
    | "grok-4.7" | "acp-grok-4-7" -> Ok Grok_4_7
    | "runtime" | "default" | "auto" | "unknown" | "unspecified" | "none" ->
        Error Opaque_placeholder_tag
    | other ->
        let sep_opt =
          match String.index_opt other '-' with
          | Some idx -> Some idx
          | None -> String.index_opt other '/'
        in
        (match sep_opt with
         | None -> Error Opaque_placeholder_tag
         | Some idx ->
             let vendor_slug = String.sub other 0 idx in
             let version_slug =
               String.sub other (idx + 1) (String.length other - idx - 1)
             in
             if String.length vendor_slug = 0 || String.length version_slug = 0
             then Error Opaque_placeholder_tag
             else Ok (Named_release { vendor_slug; version_slug }))

let parse_model_identity ~provider_family ~wire_model_tag ~transport ~slot_id =
  let slot_trimmed = String.trim slot_id in
  if String.length slot_trimmed = 0 then Error Empty_slot_id
  else
    match decode_model_release_boundary wire_model_tag with
    | Error _ as err -> err
    | Ok release ->
        Ok
          {
            provider_family;
            release;
            canonical_model_id = model_release_to_string release;
            transport;
            slot_id = slot_trimmed;
          }

let validate_model_identity ~provider_family ~canonical_model_id ~transport
    ~slot_id =
  Result.map_error
    model_identity_error_to_string
    (parse_model_identity
       ~provider_family
       ~wire_model_tag:canonical_model_id
       ~transport
       ~slot_id)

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

let default_external_perception_tool = function
  | Modality_image -> "keeper_analyze_image"
  | Modality_pdf_document -> "masc_document_ocr_reader"
  | Modality_audio_stem -> "vst_phrase_audio_analyzer"
  | Modality_midi_or_alphatex -> "alphatex_score_inspector"
  | Modality_video_frames -> "masc_video_keyframe_reader"

let modality_equal a b =
  match (a, b) with
  | Modality_image, Modality_image
  | Modality_pdf_document, Modality_pdf_document
  | Modality_audio_stem, Modality_audio_stem
  | Modality_midi_or_alphatex, Modality_midi_or_alphatex
  | Modality_video_frames, Modality_video_frames ->
      true
  | ( ( Modality_image | Modality_pdf_document | Modality_audio_stem
      | Modality_midi_or_alphatex | Modality_video_frames ),
      _ ) ->
      false

let route_multimodal_input ~native_modalities ~ticket_id ~artifact_sha256
    ~modality ~question =
  if List.exists (modality_equal modality) native_modalities then `Admit_native
  else
    `Delegate_external
      {
        ticket_id;
        artifact_sha256;
        modality;
        delegated_tool = default_external_perception_tool modality;
        question;
      }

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

let transition_slot_posture ~posture (slot : system1_slot) : system1_slot =
  { slot with posture }

let slot_is_serving (slot : system1_slot) =
  match slot.posture with
  | Slot_serving -> true
  | Slot_resting_until _ | Slot_unavailable _ -> false

let find_first_serving_slot slots =
  let rec loop idx = function
    | [] -> None
    | (slot : system1_slot) :: rest ->
        if slot_is_serving slot then Some (slot, idx) else loop (idx + 1) rest
  in
  loop 0 slots

let escalate_or_degrade ~system2_available ~panel_size reason reason_text =
  if system2_available then
    Escalate_system2_deliberation
      { reason; panel_size = max 2 panel_size }
  else Degraded_deterministic_heuristic { reason = reason_text }

let select_cognitive_route ~slots ~stakes ~prior_system1 ~system2_available
    ~panel_size =
  match stakes with
  | Structural_or_capital_commitment ->
      escalate_or_degrade
        ~system2_available
        ~panel_size
        High_stakes_capital_or_constitution
        "structural commitment requires System-2 deliberation, which is unavailable"
  | Routine_triage ->
      (match prior_system1 with
       | System1_contradiction_flagged detail ->
           escalate_or_degrade
             ~system2_available
             ~panel_size
             (Ambiguous_contradiction_detected detail)
             ("contradiction flagged (" ^ detail ^ ") with System-2 unavailable")
       | System1_needs_deliberation detail ->
           escalate_or_degrade
             ~system2_available
             ~panel_size
             (System1_requested_deliberation detail)
             ("System-1 requested deliberation (" ^ detail ^ ") with System-2 unavailable")
       | No_prior_system1 | System1_grounded ->
           (match find_first_serving_slot slots with
            | Some (chosen_slot, fallback_depth) ->
                Route_system1_fast { chosen_slot; fallback_depth }
            | None ->
                escalate_or_degrade
                  ~system2_available
                  ~panel_size
                  All_system1_slots_unavailable
                  "all System-1 slots resting/unavailable and System-2 unavailable"))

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

let resolve_fusion_stage ~ambiguous_reason = function
  | Some (Fusion_consensus { yes_votes; total_votes; synthesis }) ->
      Verdict_approved
        {
          stage_reached = "stage_c_fusion";
          evidence =
            `Assoc
              [
                ("yes_votes", `Int yes_votes);
                ("total_votes", `Int total_votes);
                ("synthesis", `String synthesis);
              ];
        }
  | Some (Fusion_vetoed { dissent_summary }) ->
      Verdict_rejected
        { stage_reached = "stage_c_fusion"; reason = dissent_summary }
  | None ->
      Verdict_escalate_system2
        { reason = ambiguous_reason }

let evaluate_judgment_pipeline ~hook ~exact ~fusion =
  match hook with
  | Hook_reject { rule_id; detail } ->
      Verdict_rejected
        {
          stage_reached = "stage_a_hook";
          reason = Printf.sprintf "%s: %s" rule_id detail;
        }
  | Hook_pass ->
      (match exact with
       | None ->
           Verdict_approved
             {
               stage_reached = "stage_a_hook";
               evidence = `Assoc [ ("hook", `String "pass") ];
             }
       | Some (Exact_grounded { schema_id; value }) ->
           Verdict_approved
             {
               stage_reached = "stage_b_exact";
               evidence =
                 `Assoc
                   [
                     ("schema_id", `String schema_id);
                     ("value", value);
                   ];
             }
       | Some (Exact_ambiguous { schema_id; reason }) ->
           resolve_fusion_stage
             ~ambiguous_reason:(schema_id ^ ": " ^ reason)
             fusion
       | Some (Exact_schema_violation msg) ->
           Verdict_rejected
             { stage_reached = "stage_b_exact"; reason = msg })
  | Hook_require_exact ->
      (match exact with
       | None ->
           Verdict_rejected
             {
               stage_reached = "stage_b_exact";
               reason = "hook mandated Exact Lane output, but none was supplied";
             }
       | Some (Exact_grounded { schema_id; value }) ->
           Verdict_approved
             {
               stage_reached = "stage_b_exact";
               evidence =
                 `Assoc
                   [
                     ("schema_id", `String schema_id);
                     ("value", value);
                   ];
             }
       | Some (Exact_ambiguous { schema_id; reason }) ->
           resolve_fusion_stage
             ~ambiguous_reason:(schema_id ^ ": " ^ reason)
             fusion
       | Some (Exact_schema_violation msg) ->
           Verdict_rejected
             { stage_reached = "stage_b_exact"; reason = msg })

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

let validate_addon_lane_manifest (m : addon_lane_manifest) =
  let lane_id = String.trim m.lane_id in
  let in_schema = String.trim m.input_schema_id in
  let out_schema = String.trim m.output_schema_id in
  if String.length lane_id = 0 then Error "addon lane_id must not be empty"
  else if m.protocol_version < 1 then
    Error "addon protocol_version must be >= 1"
  else if m.capabilities = [] then
    Error "addon capabilities list must not be empty"
  else if String.length in_schema = 0 || String.length out_schema = 0 then
    Error "addon input_schema_id and output_schema_id must not be empty"
  else
    Ok
      {
        m with
        lane_id;
        input_schema_id = in_schema;
        output_schema_id = out_schema;
      }

let provider_family_to_string = function
  | Anthropic -> "anthropic"
  | Openai -> "openai"
  | Gemini -> "gemini"
  | Local_openai_compat -> "local_openai_compat"
  | Official_cli_seat -> "official_cli_seat"
  | Custom_provider name -> "custom:" ^ name

let transport_to_string = function
  | Http_rest_sse -> "http_rest_sse"
  | Grpc_stream -> "grpc_stream"
  | Acp_stdio -> "acp_stdio"
  | Mcp_jsonrpc -> "mcp_jsonrpc"
  | Cli_oneshot -> "cli_oneshot"

let modality_to_string = function
  | Modality_image -> "image"
  | Modality_pdf_document -> "pdf_document"
  | Modality_audio_stem -> "audio_stem"
  | Modality_midi_or_alphatex -> "midi_or_alphatex"
  | Modality_video_frames -> "video_frames"

let resolved_model_identity_to_yojson (id : resolved_model_identity) :
    Yojson.Safe.t =
  `Assoc
    [
      ("provider_family", `String (provider_family_to_string id.provider_family));
      ("release", `String (model_release_to_string id.release));
      ("canonical_model_id", `String id.canonical_model_id);
      ("transport", `String (transport_to_string id.transport));
      ("slot_id", `String id.slot_id);
    ]

let ticket_to_yojson (t : media_perception_ticket) : Yojson.Safe.t =
  `Assoc
    [
      ("ticket_id", `String t.ticket_id);
      ("artifact_sha256", `String t.artifact_sha256);
      ("modality", `String (modality_to_string t.modality));
      ("delegated_tool", `String t.delegated_tool);
      ("question", `String t.question);
    ]

let observation_to_yojson (o : media_observation) : Yojson.Safe.t =
  `Assoc
    [
      ("ticket_id", `String o.ticket_id);
      ("artifact_sha256", `String o.artifact_sha256);
      ("modality", `String (modality_to_string o.modality));
      ("interpreter_tool", `String o.interpreter_tool);
      ("structured_summary", o.structured_summary);
    ]

let stop_to_yojson = function
  | Completed_end_turn -> `Assoc [ ("reason", `String "completed_end_turn") ]
  | Tool_boundary_yield -> `Assoc [ ("reason", `String "tool_boundary_yield") ]
  | Context_budget_reached ->
      `Assoc [ ("reason", `String "context_budget_reached") ]
  | Preempted_by_interrupt ->
      `Assoc [ ("reason", `String "preempted_by_interrupt") ]
  | Provider_refusal detail ->
      `Assoc
        [
          ("reason", `String "provider_refusal");
          ("detail", `String detail);
        ]

let payload_to_yojson = function
  | Cognitive_delta { text; reasoning_tokens } ->
      `Assoc
        [
          ("kind", `String "cognitive_delta");
          ("text", `String text);
          ("reasoning_tokens", `Int reasoning_tokens);
        ]
  | Tool_intent { call_id; tool_name; args_json } ->
      `Assoc
        [
          ("kind", `String "tool_intent");
          ("call_id", `String call_id);
          ("tool_name", `String tool_name);
          ("args", args_json);
        ]
  | Media_perception_request ticket ->
      `Assoc
        [
          ("kind", `String "media_perception_request");
          ("ticket", ticket_to_yojson ticket);
        ]
  | Media_perception_resolved obs ->
      `Assoc
        [
          ("kind", `String "media_perception_resolved");
          ("observation", observation_to_yojson obs);
        ]
  | Exact_structured_output { schema_id; payload } ->
      `Assoc
        [
          ("kind", `String "exact_structured_output");
          ("schema_id", `String schema_id);
          ("payload", payload);
        ]
  | Usage_settlement
      { input_tokens; cached_input_tokens; output_tokens; latency_ms } ->
      `Assoc
        [
          ("kind", `String "usage_settlement");
          ("input_tokens", `Int input_tokens);
          ("cached_input_tokens", `Int cached_input_tokens);
          ("output_tokens", `Int output_tokens);
          ("latency_ms", `Int latency_ms);
        ]
  | Terminal_stop stop ->
      `Assoc
        [
          ("kind", `String "terminal_stop");
          ("stop", stop_to_yojson stop);
        ]

let envelope_to_yojson (env : envelope) : Yojson.Safe.t =
  `Assoc
    [
      ("signal_id", `String env.signal_id);
      ("turn_id", `String env.turn_id);
      ("model", resolved_model_identity_to_yojson env.model);
      ("payload", payload_to_yojson env.payload);
    ]

let escalation_reason_to_yojson = function
  | All_system1_slots_unavailable -> `String "all_system1_slots_unavailable"
  | High_stakes_capital_or_constitution ->
      `String "high_stakes_capital_or_constitution"
  | System1_requested_deliberation detail ->
      `Assoc
        [
          ("kind", `String "system1_requested_deliberation");
          ("detail", `String detail);
        ]
  | Ambiguous_contradiction_detected detail ->
      `Assoc
        [
          ("kind", `String "ambiguous_contradiction_detected");
          ("detail", `String detail);
        ]

let posture_to_yojson = function
  | Slot_serving -> `Assoc [ ("state", `String "serving") ]
  | Slot_resting_until { release_epoch_s; reason } ->
      `Assoc
        [
          ("state", `String "resting");
          ("release_epoch_s", `Int release_epoch_s);
          ("reason", `String reason);
        ]
  | Slot_unavailable detail ->
      `Assoc
        [ ("state", `String "unavailable"); ("detail", `String detail) ]

let slot_to_yojson (s : system1_slot) : Yojson.Safe.t =
  `Assoc
    [
      ("slot_id", `String s.slot_id);
      ("identity", resolved_model_identity_to_yojson s.identity);
      ("posture", posture_to_yojson s.posture);
    ]

let cognitive_route_to_yojson = function
  | Route_system1_fast { chosen_slot; fallback_depth } ->
      `Assoc
        [
          ("route", `String "system1_fast");
          ("chosen_slot", slot_to_yojson chosen_slot);
          ("fallback_depth", `Int fallback_depth);
        ]
  | Escalate_system2_deliberation { reason; panel_size } ->
      `Assoc
        [
          ("route", `String "system2_deliberation");
          ("reason", escalation_reason_to_yojson reason);
          ("panel_size", `Int panel_size);
        ]
  | Degraded_deterministic_heuristic { reason } ->
      `Assoc
        [
          ("route", `String "degraded_deterministic_heuristic");
          ("reason", `String reason);
        ]

let judgment_verdict_to_yojson = function
  | Verdict_approved { stage_reached; evidence } ->
      `Assoc
        [
          ("verdict", `String "approved");
          ("stage_reached", `String stage_reached);
          ("evidence", evidence);
        ]
  | Verdict_rejected { stage_reached; reason } ->
      `Assoc
        [
          ("verdict", `String "rejected");
          ("stage_reached", `String stage_reached);
          ("reason", `String reason);
        ]
  | Verdict_escalate_system2 { reason } ->
      `Assoc
        [
          ("verdict", `String "escalate_system2");
          ("reason", `String reason);
        ]

let addon_capability_to_string = function
  | Addon_observe -> "observe"
  | Addon_act -> "act"
  | Addon_exact_judge -> "exact_judge"
  | Addon_media_decoder -> "media_decoder"
  | Addon_music_dsp -> "music_dsp"

let addon_lane_manifest_to_yojson (m : addon_lane_manifest) : Yojson.Safe.t =
  `Assoc
    [
      ("lane_id", `String m.lane_id);
      ("protocol_version", `Int m.protocol_version);
      ("transport", `String (transport_to_string m.transport));
      ( "capabilities",
        `List
          (List.map
             (fun c -> `String (addon_capability_to_string c))
             m.capabilities) );
      ("input_schema_id", `String m.input_schema_id);
      ("output_schema_id", `String m.output_schema_id);
    ]
