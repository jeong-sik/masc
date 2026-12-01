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

let forbidden_model_placeholders =
  [ "runtime"; "default"; "auto"; "unknown"; "unspecified"; "none" ]

let validate_model_identity ~provider_family ~canonical_model_id ~transport
    ~slot_id =
  let model_trimmed = String.trim canonical_model_id in
  let slot_trimmed = String.trim slot_id in
  let lower = String.lowercase_ascii model_trimmed in
  if String.length model_trimmed = 0 then
    Error "canonical_model_id must not be empty"
  else if List.exists (String.equal lower) forbidden_model_placeholders then
    Error
      (Printf.sprintf
         "opaque placeholder model_id %S is forbidden; bind the concrete model release ID"
         model_trimmed)
  else if String.length slot_trimmed = 0 then
    Error "slot_id must not be empty"
  else
    Ok
      {
        provider_family;
        canonical_model_id = model_trimmed;
        transport;
        slot_id = slot_trimmed;
      }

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

let record_slot_outcome ~succeeded (slot : system1_slot) : system1_slot =
  if succeeded then { slot with consecutive_failures = 0; healthy = true }
  else
    let failures = slot.consecutive_failures + 1 in
    let tripped = failures >= max 1 slot.max_failures_before_trip in
    { slot with consecutive_failures = failures; healthy = not tripped }

let find_first_healthy_slot slots =
  let rec loop idx = function
    | [] -> None
    | (slot : system1_slot) :: rest ->
        if slot.healthy then Some (slot, idx) else loop (idx + 1) rest
  in
  loop 0 slots

let escalate_or_degrade ~system2_available ~panel_size reason reason_text =
  if system2_available then
    Escalate_system2_deliberation
      { reason; panel_size = max 2 panel_size }
  else Degraded_deterministic_heuristic { reason = reason_text }

let select_cognitive_route ~slots ~high_stakes ~contradiction_detected
    ~prior_system1_confidence_bps ~confidence_threshold_bps ~system2_available
    ~panel_size =
  if high_stakes then
    escalate_or_degrade
      ~system2_available
      ~panel_size
      High_stakes_capital_or_constitution
      "high-stakes decision with System-2 unavailable"
  else if contradiction_detected then
    escalate_or_degrade
      ~system2_available
      ~panel_size
      Ambiguous_contradiction_detected
      "contradictory claims detected with System-2 unavailable"
  else
    match prior_system1_confidence_bps with
    | Some observed when observed < confidence_threshold_bps ->
        escalate_or_degrade
          ~system2_available
          ~panel_size
          (Low_system1_confidence
             { observed_bps = observed; threshold_bps = confidence_threshold_bps })
          "System-1 confidence below threshold and System-2 unavailable"
    | Some _ | None ->
        (match find_first_healthy_slot slots with
         | Some (chosen_slot, fallback_depth) ->
             Route_system1_fast { chosen_slot; fallback_depth }
         | None ->
             escalate_or_degrade
               ~system2_available
               ~panel_size
               All_system1_slots_tripped
               "all System-1 slots tripped and System-2 unavailable")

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

let resolve_fusion_stage = function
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
        { reason = "stage_b_exact uncertain; awaiting stage_c_fusion panel" }

let evaluate_judgment_pipeline ~min_exact_confidence_bps ~hook ~exact ~fusion =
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
       | Some (Exact_accepted { schema_id; confidence_bps; value }) ->
           if confidence_bps >= min_exact_confidence_bps then
             Verdict_approved
               {
                 stage_reached = "stage_b_exact";
                 evidence =
                   `Assoc
                     [
                       ("schema_id", `String schema_id);
                       ("confidence_bps", `Int confidence_bps);
                       ("value", value);
                     ];
               }
           else resolve_fusion_stage fusion
       | Some (Exact_uncertain { schema_id = _; confidence_bps = _; reason = _ })
         ->
           resolve_fusion_stage fusion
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
       | Some (Exact_accepted { schema_id; confidence_bps; value }) ->
           if confidence_bps >= min_exact_confidence_bps then
             Verdict_approved
               {
                 stage_reached = "stage_b_exact";
                 evidence =
                   `Assoc
                     [
                       ("schema_id", `String schema_id);
                       ("confidence_bps", `Int confidence_bps);
                       ("value", value);
                     ];
               }
           else resolve_fusion_stage fusion
       | Some (Exact_uncertain { schema_id = _; confidence_bps = _; reason = _ })
         ->
           resolve_fusion_stage fusion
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
      ("confidence_bps", `Int o.confidence_bps);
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
  | Exact_structured_output { schema_id; payload; confidence_bps } ->
      `Assoc
        [
          ("kind", `String "exact_structured_output");
          ("schema_id", `String schema_id);
          ("confidence_bps", `Int confidence_bps);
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
  | All_system1_slots_tripped -> `String "all_system1_slots_tripped"
  | High_stakes_capital_or_constitution ->
      `String "high_stakes_capital_or_constitution"
  | Low_system1_confidence { observed_bps; threshold_bps } ->
      `Assoc
        [
          ("kind", `String "low_system1_confidence");
          ("observed_bps", `Int observed_bps);
          ("threshold_bps", `Int threshold_bps);
        ]
  | Ambiguous_contradiction_detected ->
      `String "ambiguous_contradiction_detected"

let slot_to_yojson (s : system1_slot) : Yojson.Safe.t =
  `Assoc
    [
      ("slot_id", `String s.slot_id);
      ("identity", resolved_model_identity_to_yojson s.identity);
      ("consecutive_failures", `Int s.consecutive_failures);
      ("max_failures_before_trip", `Int s.max_failures_before_trip);
      ("healthy", `Bool s.healthy);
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
