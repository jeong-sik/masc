(** Keeper Agent.run result surface helpers. *)

open Keeper_agent_prompt_metrics
open Keeper_agent_tool_surface

type tool_call_detail =
  { tool_name : string
  ; provider : string
  ; execution_outcome : Tool_result.tool_call_outcome
      (** Typed [Tool_result.Ok]/[Error] truth captured at the AGENT_CORE hook boundary.
          Turn-local only; durable audit is written by [Keeper_tool_call_log].

          A [string] rendering of this used to sit beside it, described as a
          progress-classification label kept for receipt compatibility. Both
          were derived from the same success bool on adjacent lines, and the
          string was the one every reader consulted while this field -- the one
          documented as the truth -- had none. The receipt JSON still carries
          the rendering, produced here by
          [Tool_result.string_of_tool_call_outcome]. *)
  ; command_result : Keeper_command_result.t option
  ; typed_outcome : Keeper_tool_outcome.t option
  ; latency_ms : float
  ; task_id : string option
  ; route_evidence : Yojson.Safe.t option
  ; input_fingerprint : Agent_core_sha256.t option
  ; output_fingerprint : Agent_core_sha256.t option
  }

type operator_disposition =
  { disposition : Keeper_execution_receipt.operator_disposition_kind
  ; reason : Keeper_execution_receipt.operator_disposition_reason
  }

let tool_call_detail_to_json (detail : tool_call_detail) =
  let route_evidence_field =
    match detail.route_evidence with
    | Some evidence -> [ ("route_evidence", evidence) ]
    | None -> []
  in
  let task_id_field =
    match detail.task_id with
    | Some task_id -> [ ("task_id", `String task_id) ]
    | None -> []
  in
  let typed_outcome_field =
    match detail.typed_outcome with
    | Some outcome -> [ ("typed_outcome", Keeper_tool_outcome.to_json outcome) ]
    | None -> []
  in
  let input_fingerprint_field =
    match detail.input_fingerprint with
    | Some fingerprint ->
      [ ("input_fingerprint", `String (Agent_core_sha256.to_hex fingerprint)) ]
    | None -> []
  in
  let output_fingerprint_field =
    match detail.output_fingerprint with
    | Some fingerprint ->
      [ ("output_fingerprint", `String (Agent_core_sha256.to_hex fingerprint)) ]
    | None -> []
  in
  `Assoc
    ([
       ("tool_name", `String detail.tool_name);
       ("provider", `String detail.provider);
       ( "outcome"
       , `String (Tool_result.string_of_tool_call_outcome detail.execution_outcome) );
       ("latency_ms", `Float detail.latency_ms);
     ]
     @ typed_outcome_field
     @ task_id_field
     @ input_fingerprint_field
     @ output_fingerprint_field
     @ route_evidence_field)

let tool_names_of_calls (tool_calls : tool_call_detail list) : string list =
  tool_calls
  |> List.map (fun detail ->
    Keeper_tool_descriptor_resolution.canonical_tool_name detail.tool_name)
;;

(* Prompt tokens a local runtime (llama-server, Ollama) reports in its wire
   timings: [cache_n] reused from the KV cache, [prompt_n] freshly
   prefilled. Summed over the turn's provider responses that reported both;
   [None] when none did. Cloud providers report cache use as usage instead. *)
type wire_prompt_tokens =
  { cache_n : int
  ; prompt_n : int
  }

(** Result of a single Agent.run() keeper turn. *)
type run_result =
  { response_text : string
  ; turn_outcome : Keeper_turn_outcome.t
  ; terminal_effect_receipt : Keeper_tool_execution.terminal_effect_receipt option
  ; model_used : string
  ; runtime_id : string
  ; max_context : int
  ; prompt_metrics : prompt_metrics
  ; ctx_composition : ctx_composition_metrics
  ; runtime_observation : Runtime_observation.runtime_observation option
  ; turn_count : int
  ; final_agent_core_turn_ordinal : int option
  ; usage : Agent_core.Types.api_usage
  ; usage_reported : bool
  ; usage_scope : Runtime_usage_scope.t
  ; tool_calls : tool_call_detail list
  ; completion_contract_result : Keeper_execution_receipt.completion_contract_result
  ; operator_disposition : operator_disposition option
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; history : Keeper_turn_history.t option
  ; cooperative_boundary : Agent_core.Agent.Advanced.tool_boundary option
  ; trace_ref : Agent_core.Raw_trace.run_ref option
  ; run_validation : Agent_core.Raw_trace.run_validation option
  ; stop_reason : Runtime_agent.stop_reason
  ; inference_telemetry : Agent_core.Types.inference_telemetry option
  ; wire_prompt_tokens : wire_prompt_tokens option
  ; tool_surface : tool_surface_metrics
  }

let recorded_usage (result : run_result) : Turn_record.usage * int option =
  let reported =
    Turn_record.usage_of_reported_counts
      ~scope:result.usage_scope
      ~usage:(if result.usage_reported then Some result.usage else None)
      ~telemetry:result.inference_telemetry
  in
  let context =
    Option.bind result.runtime_observation (fun observation -> observation.request_context)
  in
  match context with
  | None -> reported, None
  | Some request ->
    let turn_output =
      match reported.scope with
      | Runtime_usage_scope.Turn_total -> reported.output_tokens
      | Per_request | Conversation_cumulative | Usage_scope_unavailable -> None
    in
    let output_tokens, cache =
      match request.provenance with
      | Turn_input_provenance.Measured_request -> request.output_tokens, request.cache
      | Context_estimate | Agent_held_context -> None, None
    in
    ( Turn_record.usable_counts
      { Turn_record.input_tokens = Some request.input_tokens
      ; output_tokens
      ; cache_creation_input_tokens = Option.bind cache (fun c -> c.cache_creation_input_tokens)
      ; cache_read_input_tokens = Option.bind cache (fun c -> c.cache_read_input_tokens)
      ; scope = Runtime_usage_scope.Per_request
      ; input_provenance = Some request.provenance
      }
    , turn_output )
;;

(* What a turn settled. The two degraded-retry lanes sit beside the result
   rather than inside it, so an errored turn carries them too: the failure path
   is where the "a lane is pending means a retry ran" misread survived after
   #37375 fixed the receipt, and a verdict that only rides a success value
   cannot reach it.

   Both are decided once, in [Keeper_agent_run_receipt.finalize], beside the
   runtime observation that says whether a provider answered. Neither is a
   caller's to assert. *)
type turn_settlement =
  { result : (run_result, Agent_core.Error.t) result
  ; reply_capture : Keeper_reply_capture.t option
  ; degraded_retry_applied : Keeper_error_classify.degraded_retry option
  ; degraded_retry_deferred : Keeper_error_classify.degraded_retry option
  ; spend : Keeper_turn_spend.attempt list
  ; settled_start : Keeper_unsettled_spend.settled_start option
  }

(* A turn that ended before [Keeper_agent_run_receipt.finalize] ran. It wrote
   no receipt, so it took up no deferred lane and left none behind: both empty
   here means nothing happened, not that the answer is unknown. Named once
   because six exits reach it -- context preparation, tool setup, checkpoint
   admission, gate evidence, the authority gate and a continuation that could
   not be consumed. *)
let not_dispatched error =
  { result = Error error
  ; reply_capture = None
  ; degraded_retry_applied = None
  ; degraded_retry_deferred = None
  ; spend = []
  ; settled_start = None
  }
;;

let tool_names (result : run_result) = tool_names_of_calls result.tool_calls
let tool_call_count (result : run_result) = List.length result.tool_calls
