(** Model_inference_metrics_parser — JSONL row parsers for
    {!Model_inference_metrics}.

    Owns [parse_telemetry_entry] (decisions.jsonl rows) and
    [parse_cost_entry] (date-split cost rows), plus the model-attribution
    helpers (runtime name canonicalization, provider hints) that both
    parsers share. Produces internal
    {!Model_inference_metrics_entry.raw_entry} values tagged with the
    typed {!Model_inference_metrics_entry.parse_error} reason on
    failure.

    Stage 04 of the godfile decomposition build plan
    (docs/audit/2026-05-18-godfile-decomposition-build-plan.html, Lane A).
    Internal sibling module of the facade; do not call directly from
    outside the library. *)

open Model_inference_metrics_entry

open Result.Syntax

(* ── Model attribution helpers ──────────────────────────── *)

(* [provider_context.executed_runtime_id] is the candidate that answered:
   a runtime id, or [null] when the turn reached none.
   [provider_context.runtime_id] is the lane the turn was assigned; in-turn
   failover can answer elsewhere, and a turn that failed before any candidate
   answered has no answerer, so the lane never stands in for one (#38570). A
   provider context without the field carries no runtime attribution; one
   whose field is anything else -- a number, a blank string -- is refused as
   such rather than read as absent, so the refusal names the broken field. *)
let runtime_answerer_of_provider_context
      (fields : (string * Yojson.Safe.t) list)
  : (Runtime_answerer.t option, parse_error) result
  =
  match List.assoc_opt "executed_runtime_id" fields with
  | None -> Ok None
  | Some `Null -> Ok (Some Runtime_answerer.Not_observed)
  | Some (`String _) ->
    (match json_string_field_opt "executed_runtime_id" fields with
     | Some runtime_id -> Ok (Some (Runtime_answerer.Executed runtime_id))
     | None -> Error Invalid_executed_runtime_id)
  | Some _ -> Error Invalid_executed_runtime_id
;;

(* The first provider context that says anything about the answerer. *)
let runtime_model_attribution provider_context_fields
  : (string option, parse_error) result
  =
  let rec first = function
    | [] -> Ok None
    | fields :: rest ->
      (match runtime_answerer_of_provider_context fields with
       | Ok None -> first rest
       | Ok (Some answerer) ->
         Ok (Some (Runtime_answerer.to_label answerer ^ " (runtime)"))
       | Error e -> Error e)
  in
  first provider_context_fields
;;

let assoc_fields_opt key fields =
  match List.assoc_opt key fields with
  | Some (`Assoc nested) -> Some nested
  | _ -> None
;;

let first_json_string_field_opt key field_sets =
  List.find_map (json_string_field_opt key) field_sets
;;

let field_values name fields =
  List.filter_map (fun (key, value) -> if String.equal name key then Some value else None) fields
;;

let read_outcome = function
  | [] | [ `Null ] -> Error Missing_outcome
  | [ `String raw ] when String.trim raw = "" -> Error Missing_outcome
  | [ `String raw ] ->
    (match Keeper_decision_outcome.of_string raw with
     | Some outcome -> Ok outcome
     | None -> Error Invalid_outcome)
  | [ _ ] | _ :: _ :: _ -> Error Invalid_outcome
;;

let decision_outcome fields telemetry =
  let* reported = read_outcome (field_values "outcome" telemetry) in
  match field_values "outcome" fields with
  | [] -> Ok reported
  | values ->
    let* turn = read_outcome values in
    (* The previous writer gave every returned run a successful inner
       outcome. The enclosing turn explicitly identifies both control stops. *)
    (match turn, reported with
     | (Keeper_decision_outcome.Checkpoint | Input_required), Success -> Ok turn
     | (Success | Checkpoint | Input_required | Failed | Rested),
       (Success | Checkpoint | Input_required | Failed | Rested) ->
       if turn = reported then Ok turn else Error Invalid_outcome)
;;

let success_inference_identity fields telemetry_fields =
  match
    field_values "trace_id" fields,
    field_values "turn_id" fields,
    field_values "agent_core_turn_ordinal" telemetry_fields
  with
  | [ `String trace_id ], [ `Int keeper_turn_id ], [ `Int agent_core_turn_ordinal ]
    when (not (String.equal (String.trim trace_id) ""))
         && keeper_turn_id > 0
         && agent_core_turn_ordinal >= 0 ->
    Ok
      (Some
         (Cost_ledger.Turn_inference
            { Cost_ledger.trace_id = trace_id
            ; keeper_turn_id
            ; agent_core_turn_ordinal
            }))
  | _ -> Error Missing_success_inference_identity
;;

let required_bool_field fields key error =
  match field_values key fields with
  | [ `Bool value ] -> Ok value
  | [] | [ _ ] | _ :: _ :: _ -> Error error
;;

(* ── decisions.jsonl parser ─────────────────────────────── *)

(* Ask the platform conversion instead of guessing a time_t range. Invalid
   stored epochs must not reach either bucket arithmetic or UI date formatting. *)
let renderable_timestamp ts =
  Float.is_finite ts &&
  try ignore (Unix.gmtime ts); true with
  | Unix.Unix_error _ | Invalid_argument _ -> false

let parse_telemetry_entry (json : Yojson.Safe.t) ~since_unix
  : (raw_entry, parse_error) result
  =
  match Safe_ops.json_float_opt "ts_unix" json with
  | None -> Error Missing_ts_unix
  | Some ts when not (renderable_timestamp ts) -> Error Invalid_ts_unix
  | Some ts when ts < since_unix -> Error Out_of_window
  | Some ts ->
    (match json with
    | `Assoc fields ->
      (* Read outer record fields available for both success and error turns *)
      let outer_tool_call_count =
        match List.assoc_opt "tool_call_count" fields with
        | Some (`Int n) -> n
        | _ -> 0
      in
      let outer_tools_used =
        match List.assoc_opt "tools_used" fields with
        | Some (`List xs) ->
          List.filter_map
            (function
              | `String s when String.length s > 0 -> Some s
              | _ -> None)
            xs
        | _ -> []
      in
      (match List.assoc_opt "telemetry" fields with
       | Some (`Assoc tfields) ->
         let provider_context_fields =
           match assoc_fields_opt "provider_context" fields with
           | Some provider_context -> [ provider_context ]
           | None -> []
         in
         let* executed_runtime_id = match provider_context_fields with
           | [] -> Ok None
           | fields :: _ ->
             Result.map (function
               | Some (Runtime_answerer.Executed id) -> Some id
               | Some Runtime_answerer.Not_observed | None -> None)
               (runtime_answerer_of_provider_context fields) in
         let model_attribution_field_sets = tfields :: provider_context_fields in
         let runtime_model_attribution =
           runtime_model_attribution provider_context_fields
         in
         let outcome_result = decision_outcome fields tfields in
         (* A failed or rested turn ended without a run result; both are read
            the same way and keep their own outcome. *)
         let no_result_outcome =
           match outcome_result with
           | Ok (Keeper_decision_outcome.(Failed | Rested) as outcome) -> Some outcome
           | Ok Keeper_decision_outcome.(Success | Checkpoint | Input_required)
           | Error _ -> None
         in
         (match no_result_outcome with
         | Some no_result_outcome -> (
           (* Error turns: attribute to the runtime that answered, or to the
              unobserved label when none did. No silent [__error__] marker —
              a row without the attribution field is refused so the caller
              sees the gap typed. A failed call can still be charged: the
              cost its telemetry reports is kept, and the aggregate adds it
              (one with none reported stays out). Its usage stays with its
              readings, which add no cost, so nothing counts twice. *)
           let model_result : (string, parse_error) result =
             match runtime_model_attribution with
             | Ok (Some model) -> Ok model
             | Ok None -> Error Missing_error_model_attribution
             | Error e -> Error e
           in
           match model_result with
           | Error _ as e -> e
           | Ok model ->
           let* usage_reported =
             required_bool_field
               tfields
               "usage_reported"
               Missing_usage_reported
           in
           let* telemetry_reported =
             required_bool_field
               tfields
               "telemetry_reported"
               Missing_telemetry_reported
           in
           Ok
             { model
             ; executed_runtime_id
             ; inference_key = None
             ; ledger_row = No_ledger_row
             ; ts_unix = ts
             ; outcome = Some no_result_outcome
             ; stop_reason = json_string_field_opt "stop_reason" tfields
             ; turn_lane = json_string_field_opt "turn_lane" tfields
             ; tok_per_sec = None
             ; prompt_tok_per_sec = None
             ; hw_decode_tok_per_sec = None
             ; peak_memory_gb = None
             ; thinking_enabled = None
             ; latency_ms = None
             ; input_tokens = None
             ; output_tokens = None
             ; cache_read_tokens = None
             ; cache_creation_tokens = None
             ; reasoning_tokens = None
             ; cost_usd = json_float_field_opt "cost_usd" tfields
             ; tool_call_count = outer_tool_call_count
             ; tools_used = outer_tools_used
             ; usage_reported = Some usage_reported
             ; telemetry_reported = Some telemetry_reported
             ; usage_trust = Usage_counter_evidence.read ~reported:usage_reported tfields
             ; coverage_reason = json_string_field_opt "coverage_reason" tfields
             ; coverage_stage = json_string_field_opt "coverage_stage" tfields
             ; streaming_ttfrc_ms = json_float_field_opt "streaming_ttfrc_ms" tfields
             ; streaming_inter_chunk_count = json_int_field_opt "streaming_inter_chunk_count" tfields
             ; streaming_inter_chunk_avg_ms = json_float_field_opt "streaming_inter_chunk_avg_ms" tfields
             })
         | None -> (
           (* Success turns: full telemetry parsing. Model attribution is
              structural: prefer the explicit selected/model fields, then use
              the answering runtime when AGENT_CORE did not surface a concrete
              model. *)
           let model_result : (string, parse_error) result =
             match first_json_string_field_opt "selected_model" model_attribution_field_sets with
             | Some s -> Ok s
             | _ ->
               (match first_json_string_field_opt "model_used" model_attribution_field_sets with
                | Some s -> Ok s
                | _ ->
                  (match
                     first_json_string_field_opt
                       "resolved_model_id"
                       model_attribution_field_sets
                   with
                   | Some s -> Ok s
                   | None ->
                  (match runtime_model_attribution with
                   | Ok (Some model) -> Ok model
                   | Ok None -> Error Missing_success_model
                   | Error e -> Error e)))
           in
           match model_result with
           | Error _ as e -> e
           | Ok model ->
           let* usage_reported_value =
             required_bool_field
               tfields
               "usage_reported"
               Missing_usage_reported
           in
           let* telemetry_reported_value =
             required_bool_field
               tfields
               "telemetry_reported"
               Missing_telemetry_reported
           in
           let tok_per_sec_raw = json_float_field_opt "tokens_per_second" tfields in
           let prompt_tok_per_sec =
             match List.assoc_opt "prompt_per_second" tfields with
             | Some (`Float f) when f > 0.0 -> Some f
             | Some (`Int n) when n > 0 -> Some (Float.of_int n)
             | _ -> None
           in
           let hw_decode_tok_per_sec =
             match List.assoc_opt "hw_decode_tokens_per_second" tfields with
             | Some (`Float f) when f > 0.0 -> Some f
             | Some (`Int n) when n > 0 -> Some (Float.of_int n)
             | _ -> None
           in
           let peak_memory_gb =
             let read key =
               match List.assoc_opt key tfields with
               | Some (`Float f) when f > 0.0 -> Some f
               | Some (`Int n) when n > 0 -> Some (Float.of_int n)
               | _ -> None
             in
	             read "peak_memory_gb"
           in
           let latency_ms = json_positive_float_field_opt "request_latency_ms" tfields in
           let input_tokens_raw = json_int_field_opt "input_tokens" tfields in
           let output_tokens_raw = json_int_field_opt "output_tokens" tfields in
           let cache_read_tokens_raw = json_int_field_opt "cache_read_tokens" tfields in
	           let cache_creation_tokens_raw =
	             json_int_field_opt "cache_creation_tokens" tfields
	           in
           let reasoning_tokens_raw = json_int_field_opt "reasoning_tokens" tfields in
           let cost_usd_raw = json_float_field_opt "cost_usd" tfields in
           (* Per-turn thinking_enabled — emitted by keeper_unified_turn's
              append_decision_record under telemetry.thinking_enabled. Treat
              explicit null or absent as None so backfill stays clean. *)
           let thinking_enabled =
             match List.assoc_opt "thinking_enabled" tfields with
             | Some (`Bool b) -> Some b
             | _ -> None
           in
           let usage_reported = Some usage_reported_value in
           let usage_trust = Usage_counter_evidence.read ~reported:usage_reported_value tfields in
           let telemetry_reported = Some telemetry_reported_value in
           (* Outcome must be present. Previous code defaulted to "success",
              which silently classified parse failures as successful turns —
              CRITICAL for cost/error-rate accounting. *)
           let* outcome = outcome_result in
           let inference_key =
             match outcome with
             | Keeper_decision_outcome.(Success | Checkpoint) ->
               success_inference_identity fields tfields
             | Keeper_decision_outcome.Input_required ->
               (* A pause before AfterTurn has no provider ordinal. *)
               (match field_values "agent_core_turn_ordinal" tfields with
                | [] | [ `Null ] -> Ok None
                | [ `Int _ ] -> success_inference_identity fields tfields
                | [ _ ] | _ :: _ :: _ -> Error Missing_success_inference_identity)
             | Keeper_decision_outcome.(Failed | Rested) -> Ok None
           in
           Result.map
             (fun inference_key ->
                { model
                ; executed_runtime_id
                ; inference_key
                ; ledger_row = No_ledger_row
                ; ts_unix = ts
                ; outcome = Some outcome
                ; stop_reason = json_string_field_opt "stop_reason" tfields
                ; turn_lane = json_string_field_opt "turn_lane" tfields
                ; tok_per_sec = tok_per_sec_raw
                ; prompt_tok_per_sec
                ; hw_decode_tok_per_sec
                ; peak_memory_gb
                ; thinking_enabled
                ; latency_ms
                ; input_tokens = input_tokens_raw
                ; output_tokens = output_tokens_raw
                ; cache_read_tokens = cache_read_tokens_raw
                ; cache_creation_tokens = cache_creation_tokens_raw
                ; reasoning_tokens = reasoning_tokens_raw
                ; cost_usd = cost_usd_raw
                ; tool_call_count = outer_tool_call_count
                ; tools_used = outer_tools_used
                ; usage_reported
                ; telemetry_reported
                ; usage_trust
                ; coverage_reason = json_string_field_opt "coverage_reason" tfields
                ; coverage_stage = json_string_field_opt "coverage_stage" tfields
                ; streaming_ttfrc_ms = json_float_field_opt "streaming_ttfrc_ms" tfields
                ; streaming_inter_chunk_count = json_int_field_opt "streaming_inter_chunk_count" tfields
                ; streaming_inter_chunk_avg_ms = json_float_field_opt "streaming_inter_chunk_avg_ms" tfields
                })
             inference_key))
       | _ -> Error No_telemetry_object)
    | _ -> Error Not_assoc)
;;

(* ── date-split cost row parser ─────────────────────────── *)

let read_hw_decode_tok_per_sec (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt "hw_decode_tokens_per_second" fields with
  | Some (`Float f) when f > 0.0 -> Some f
  | Some (`Int n) when n > 0 -> Some (Float.of_int n)
  | _ -> None
;;

let parse_decoded_cost_entry
      (json : Yojson.Safe.t)
      ~(decoded : Cost_ledger.t)
      ~since_unix
  : (raw_entry, parse_error) result
  =
  if not (renderable_timestamp decoded.ts_unix)
  then Error Invalid_ts_unix
  else if decoded.ts_unix < since_unix
  then Error Out_of_window
  else (
    let row = decoded in
    let fields =
      match json with
      | `Assoc fields -> fields
      | _ -> []
    in
    let usage_reported, input_tokens, output_tokens, cost_usd =
      match row.source, row.usage with
      | Cost_ledger.Manual_cli, _ ->
        (* The CLI serializes omitted arguments as zeros. Only the presence
           flags distinguish an explicit zero from an omitted counter. *)
        let measured = Cost_ledger.observed_usage row json in
        let paired = Option.is_some measured.input && Option.is_some measured.output in
        paired, measured.input, measured.output, measured.price
      | Auto_trajectory _, Cost_ledger.Usage_missing -> false, None, None, None
      | Auto_trajectory _, Usage_partial { input; output; price } -> false, input, output, price
      | Auto_trajectory _, Usage_reported { input_tokens; output_tokens; cost_usd } ->
        let cost_usd =
          match Cost_ledger.cost_reporting_of_json json with
          | Cost_ledger.Cost_complete -> Some cost_usd
          | Cost_ledger.Cost_incomplete -> None
        in
        true, Some input_tokens, Some output_tokens, cost_usd
    in
    let cache_read_tokens =
      if usage_reported then json_int_field_opt "cache_read_tokens" fields else None
    in
    let cache_creation_tokens =
      if usage_reported
      then json_int_field_opt "cache_creation_tokens" fields
      else None
    in
    let usage_trust =
      match row.source, input_tokens, output_tokens with
      | Cost_ledger.Manual_cli, Some _, None | Manual_cli, None, Some _ ->
        Usage_counter_evidence.Partial
      | Manual_cli, _, _ | Auto_trajectory _, _, _ ->
        Usage_counter_evidence.read ~reported:usage_reported fields
    in
    let latency_ms = json_positive_float_field_opt "request_latency_ms" fields in
    let tok_per_sec =
      match json_positive_float_field_opt "tokens_per_second" fields with
      | Some _ as value -> value
      | None ->
        (match output_tokens, latency_ms with
         | Some output_tokens, Some latency_ms when output_tokens > 0 ->
           Some (Float.of_int output_tokens /. (latency_ms /. 1000.0))
         | _ -> None)
    in
    let prompt_tok_per_sec =
      json_positive_float_field_opt "prompt_per_second" fields
    in
    let hw_decode_tok_per_sec = read_hw_decode_tok_per_sec fields in
    let peak_memory_gb = json_positive_float_field_opt "peak_memory_gb" fields in
    let telemetry_reported =
      match field_values "telemetry_reported" fields with
      | [ `Bool reported ] -> Some reported
      | [] | [ _ ] | _ :: _ :: _ -> None
    in
    Ok
      { model = row.model
      ; executed_runtime_id = None
      ; inference_key = Cost_ledger.inference_key row
      ; ledger_row = Own_ledger_row
      ; ts_unix = row.ts_unix
      ; outcome = None
      ; stop_reason = None
      ; turn_lane = None
      ; tok_per_sec
      ; prompt_tok_per_sec
      ; hw_decode_tok_per_sec
      ; peak_memory_gb
      ; thinking_enabled = None
      ; latency_ms
      ; input_tokens
      ; output_tokens
      ; cache_read_tokens
      ; cache_creation_tokens
      ; reasoning_tokens = json_int_field_opt "reasoning_tokens" fields
      ; cost_usd
      ; tool_call_count = 0
      ; tools_used = []
      ; usage_reported = Some usage_reported
      ; telemetry_reported
      ; usage_trust
      ; coverage_reason = None
      ; coverage_stage = None
      ; streaming_ttfrc_ms = None
      ; streaming_inter_chunk_count = None
      ; streaming_inter_chunk_avg_ms = None
      })
;;

let parse_cost_entry (json : Yojson.Safe.t) ~since_unix
  : (raw_entry, parse_error) result
  =
  match Cost_ledger.of_json json with
  | Error error -> Error (Invalid_current_cost_row error)
  | Ok decoded -> parse_decoded_cost_entry json ~decoded ~since_unix
;;
