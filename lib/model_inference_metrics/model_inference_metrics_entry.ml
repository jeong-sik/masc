(** Model_inference_metrics_entry — types and arithmetic/JSON helpers
    shared by every {!Model_inference_metrics} submodule.

    Holds the public aggregate record shape (visible via the facade
    [.mli]) plus the internal [raw_entry] / [parse_error] types and
    the small utility helpers (percentile, JSON field readers, usage
    trust inference) used by the parser, reader, aggregate, and JSON
    layers.

    Stage 04 of the godfile decomposition build plan
    (docs/audit/2026-05-18-godfile-decomposition-build-plan.html, Lane A).
    Internal sibling module of the facade; do not call directly from
    outside the library. *)

module StringMap = Set_util.StringMap
module IntMap = Map.Make (Int)

(* ── Types ──────────────────────────────────────────────── *)

type recent_entry =
  { re_ts_unix : float
  ; re_outcome : string option
  ; re_stop_reason : string option
  ; re_turn_lane : string option
  ; re_input_tokens : int option
  ; re_output_tokens : int option
  ; re_cache_read_tokens : int option
  ; re_cache_creation_tokens : int option
  ; re_latency_ms : float option
  ; re_prompt_tok_per_sec : float option
  ; re_peak_memory_gb : float option
  ; re_cost_usd : float option
  ; re_tools_count : int
  ; re_usage_reported : bool option
  ; re_telemetry_reported : bool option
  ; re_usage_trust : string option
  ; re_usage_anomaly_reasons : string list
  ; re_coverage_reason : string option
  ; re_coverage_stage : string option
  ; re_streaming_ttfrc_ms : float option
  ; re_streaming_inter_chunk_count : int option
  ; re_streaming_inter_chunk_avg_ms : float option
  }

type coverage_reason_count =
  { crc_reason : string
  ; crc_count : int
  }

type cached_input = {
  ci_input_tokens : int;
  ci_cache_read_tokens : int;
  ci_sample_count : int;
}

type bucket_metric =
  { b_ts_start : float
  ; b_entry_count : int
  ; b_success_count : int
  ; b_error_count : int
  ; b_unobserved_outcome_count : int
  ; b_p50_latency_ms : float option
  ; b_p95_latency_ms : float option
  ; b_error_rate : float
  ; b_total_cost_usd : float option
  ; b_cache_hit_ratio : float option
  ; b_cached_input : cached_input option
  ; b_input_tokens : int option
  ; b_output_tokens : int option
  ; b_cache_read_tokens : int option
  }

type model_bucketed =
  { mb_model_id : string
  ; mb_buckets : bucket_metric list
  }

type coverage_status =
  | Coverage_error_only
  | Coverage_full
  | Coverage_none
  | Coverage_partial

let coverage_status_to_string = function
  | Coverage_error_only -> "error_only"
  | Coverage_full -> "full"
  | Coverage_none -> "none"
  | Coverage_partial -> "partial"

type model_stats =
  { model_id : string
  ; entry_count : int
  ; avg_tok_per_sec : float option
  ; p50_tok_per_sec : float option
  ; p95_tok_per_sec : float option
  ; prompt_avg_tok_per_sec : float option
  ; prompt_p50_tok_per_sec : float option
  ; prompt_p95_tok_per_sec : float option
  ; (* Hardware decode rate (eval_count / eval_duration from Ollama), separate
     from wall-clock tok_per_sec which includes queue wait + prefill + thinking.
     None when no entry in the window carried timings (e.g. providers other
     than Ollama or responses before AGENT_CORE started emitting inference_timings). *)
    hw_decode_avg_tok_per_sec : float option
  ; hw_decode_p50_tok_per_sec : float option
  ; hw_decode_p95_tok_per_sec : float option
  ; (* Peak memory reported by the provider for the turn. We keep the
     maximum because summing memory across turns is meaningless. *)
    max_peak_memory_gb : float option
  ; (* Fraction of turns in window where the model received think=true.
     None when no entry in window reported thinking_enabled (older jsonl rows
     before the field was emitted, or providers that don't expose it). *)
    thinking_fraction : float option
  ; avg_latency_ms : float option
  ; p50_latency_ms : float option
  ; p95_latency_ms : float option
  ; total_input_tokens : int option
  ; total_output_tokens : int option
  ; total_cache_read_tokens : int option
  ; cached_input : cached_input option
  ; total_cache_creation_tokens : int option
  ; total_reasoning_tokens : int option
  ; usage_sample_count : int
  ; telemetry_sample_count : int
  ; usage_missing_count : int
  ; telemetry_missing_count : int
  ; coverage_status : coverage_status
  ; primary_coverage_stage : string option
  ; primary_coverage_reason : string option
  ; coverage_reason_counts : coverage_reason_count list
  ; success_count : int
  ; error_count : int
  ; rested_count : int
  ; unobserved_outcome_count : int
  ; total_cost_usd : float option
  ; avg_tool_calls_per_turn : float
  ; total_tool_calls : int
  ; top_tools : (string * int) list
  ; recent_entries : recent_entry list
  ; buckets : bucket_metric list
  }

type latency_bucket =
  { lo_ms : int
  ; hi_ms : int option
  ; count : int
  }

type cost_read_diagnostics =
  { malformed_rows : int
  ; schema_violation_rows : int
  ; identity_conflict_rows : int
  }

type cost_read_result =
  (cost_read_diagnostics, Dated_jsonl.read_error) result

type decision_read_error =
  | Decision_directory_unavailable
  | Decision_files_unreadable of int
  | Decision_rows_invalid of { malformed_rows : int; schema_violation_rows : int }

type read_error =
  | Decisions_unavailable of decision_read_error
  | Costs_unavailable of Dated_jsonl.read_error

type aggregate =
  { window_minutes : int
  ; bucket_minutes : int
  ; models : model_stats list
  ; total_entries : int
  ; total_error_entries : int
  ; latency_buckets : latency_bucket list
  ; cost_read : cost_read_result
  }

(* ── Internal: in-memory representation of a parsed JSONL row ─────── *)

let read_error_to_string = function
  | Decisions_unavailable Decision_directory_unavailable -> "decision log directory unavailable"
  | Decisions_unavailable (Decision_files_unreadable count) ->
      Printf.sprintf "%d decision log files unreadable" count
  | Decisions_unavailable (Decision_rows_invalid { malformed_rows; schema_violation_rows }) ->
      Printf.sprintf "decision logs incomplete: %d malformed and %d schema-invalid rows"
        malformed_rows schema_violation_rows
  | Costs_unavailable error -> Dated_jsonl.read_error_to_string error

type ledger_row =
  | Own_ledger_row
  | No_ledger_row

type raw_entry =
  { model : string
  ; executed_runtime_id : string option
    (** Exact observed answerer from the decision, never inferred from an API model name. *)
  ; inference_key : Cost_ledger.inference_key option
  ; ledger_row : ledger_row
  ; ts_unix : float
  ; outcome : Keeper_decision_outcome.t option
    (** A ledger row alone makes no claim about the turn outcome. *)
  ; stop_reason : string option
  ; turn_lane : string option
  ; tok_per_sec : float option
  ; prompt_tok_per_sec : float option
  ; (* Hardware decode rate when present in telemetry; None when the provider
       does not populate inference_timings. *)
    hw_decode_tok_per_sec : float option
  ; peak_memory_gb : float option
  ; (* Per-turn thinking_enabled as sent to the model (adaptive classifier output).
     None for entries that predate the field or providers that don't expose it. *)
    thinking_enabled : bool option
  ; latency_ms : float option
  ; input_tokens : int option
  ; output_tokens : int option
  ; cache_read_tokens : int option
  ; cache_creation_tokens : int option
  ; reasoning_tokens : int option
  ; cost_usd : float option
  ; tool_call_count : int
  ; tools_used : string list
  ; usage_reported : bool option
  ; telemetry_reported : bool option
  ; usage_trust : string option
  ; usage_anomaly_reasons : string list
  ; coverage_reason : string option
  ; coverage_stage : string option
  ; streaming_ttfrc_ms : float option
  ; streaming_inter_chunk_count : int option
  ; streaming_inter_chunk_avg_ms : float option
  }

let measurement_eligible (entry : raw_entry) =
  match entry.outcome with
  | None | Some Keeper_decision_outcome.(Success | Checkpoint | Input_required) -> true
  | Some Keeper_decision_outcome.(Failed | Rested) -> false
;;

type counted =
  | Turn of raw_entry
  | Turn_without_ledger_row of raw_entry
  | Reading of raw_entry

(* ── Parse-level failure variants ─────────────────────────────────────────────
   A typed reason every dropped record carries so silent-default substitutions
   (1970 timestamps, "unknown" model attributions, "success" outcome on missing
   field) become compiler-enforced caller decisions.

   [Out_of_window] is not a failure — it is the normal time-filter outcome —
   but is surfaced as [Error] so the caller pattern-matches every reason and
   the compiler refuses to silently coalesce it with parse failures. *)
type parse_error =
  | Not_assoc                      (* root JSON value not an object *)
  | Invalid_ts_unix
  | Missing_ts_unix                (* ts_unix field absent or non-numeric *)
  | Out_of_window                  (* ts_unix older than [since_unix] *)
  | No_telemetry_object            (* decisions.jsonl entry without telemetry { ... } *)
  | Missing_outcome                (* telemetry.outcome absent or blank *)
  | Invalid_outcome                (* telemetry.outcome not a valid Keeper_decision_outcome.t *)
  | Missing_usage_reported
  | Missing_telemetry_reported
  | Missing_success_model          (* no selected_model / model_used / executed_runtime_id *)
  | Missing_success_inference_identity
  | Missing_error_model_attribution (* no executed_runtime_id on error turn *)
  | Invalid_executed_runtime_id    (* executed_runtime_id neither a runtime id nor null *)
  | Invalid_current_cost_row of Cost_ledger.decode_error

let parse_error_label = function
  | Not_assoc -> "not_assoc"
  | Invalid_ts_unix -> "invalid_ts_unix"
  | Missing_ts_unix -> "missing_ts_unix"
  | Out_of_window -> "out_of_window"
  | No_telemetry_object -> "no_telemetry_object"
  | Missing_outcome -> "missing_outcome"
  | Invalid_outcome -> "invalid_outcome"
  | Missing_usage_reported -> "missing_usage_reported"
  | Missing_telemetry_reported -> "missing_telemetry_reported"
  | Missing_success_model -> "missing_success_model"
  | Missing_success_inference_identity -> "missing_success_inference_identity"
  | Missing_error_model_attribution -> "missing_error_model_attribution"
  | Invalid_executed_runtime_id -> "invalid_executed_runtime_id"
  | Invalid_current_cost_row _ -> "invalid_current_cost_row"
;;

let parse_error_detail = function
  | Invalid_current_cost_row error -> Cost_ledger.decode_error_to_string error
  | (Not_assoc | Invalid_ts_unix | Missing_ts_unix | Out_of_window | No_telemetry_object | Missing_outcome | Invalid_outcome | Missing_usage_reported | Missing_telemetry_reported | Missing_success_model | Missing_success_inference_identity | Missing_error_model_attribution | Invalid_executed_runtime_id) as error -> parse_error_label error
;;

(* [Out_of_window] and [Not_assoc] are routine in mixed jsonl streams; we never
   warn on those. Everything else is a schema violation worth a single-line
   warning per occurrence so operators can trace the drop without grep-mining
   silent defaults. *)
let parse_error_is_schema_violation = function
  | Out_of_window | Not_assoc | No_telemetry_object -> false
  | Invalid_ts_unix
  | Missing_ts_unix
  | Missing_outcome
  | Invalid_outcome
  | Missing_usage_reported
  | Missing_telemetry_reported
  | Missing_success_model
  | Missing_success_inference_identity
  | Missing_error_model_attribution
  | Invalid_executed_runtime_id
  | Invalid_current_cost_row _ -> true
;;

(* ── Percentile / list helpers ──────────────────────────── *)

let average_opt (arr : float array) =
  let len = Array.length arr in
  if len = 0 then None else Some (Array.fold_left ( +. ) 0.0 arr /. Float.of_int len)
;;

let median_and_p95 (arr : float array) =
  let samples = Measured_samples.create ~capacity:(Array.length arr) () in
  Array.iter (Measured_samples.add samples) arr;
  match Measured_samples.summary_in_place Linear ~tail:P95 samples with
  | None -> None, None
  | Some { median; tail; maximum = _ } -> Some median, Some tail
;;

(* Single-pass [List.length (List.filter pred xs)] equivalent — drops
   the intermediate list allocation. Hot in per-window aggregation
   loops below where [entries] reaches thousands. *)
let count_if = List_util.count_if

;;

let complete_sum add field = function
  | [] -> None
  | first :: rest ->
    List.fold_left
      (fun total sample ->
         Option.bind total (fun total -> Option.map (add total) (field sample)))
      (field first) rest
;;

let complete_token_sum field values =
  let rec sum total = function
    | [] -> Some total
    | entry :: rest ->
      (match field entry with
       | None -> None
       | Some n ->
         if (n > 0 && total > max_int - n) || (n < 0 && total < min_int - n)
         then None
         else sum (total + n) rest)
  in
  match values with
  | [] -> None
  | _ :: _ -> sum 0 values
;;

let sum_int_opt values = complete_token_sum Option.some values

(* ── JSON field readers ─────────────────────────────────── *)

let json_float_field_opt key (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt key fields with
  | Some (`Float f) -> Some f
  | Some (`Int n) -> Some (Float.of_int n)
  | _ -> None
;;

let json_positive_float_field_opt key fields =
  match json_float_field_opt key fields with
  | Some v when v > 0.0 -> Some v
  | _ -> None
;;

let json_int_field_opt key (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Some n
  | _ -> None
;;

let json_string_field_opt key (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt key fields with
  | Some (`String s) ->
    let trimmed = String.trim s in
    if trimmed = "" then None else Some trimmed
  | _ -> None
;;

let json_string_list_field key (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt key fields with
  | Some (`List xs) ->
    List.filter_map
      (function
        | `String s ->
          let trimmed = String.trim s in
          if trimmed = "" then None else Some trimmed
        | _ -> None)
      xs
  | _ -> []
;;

(* ── Usage trust inference ──────────────────────────────── *)

(* [None] means the current row did not establish whether usage was reported.
   The parser decides whether that omission is valid for its source contract. *)
let infer_usage_trust_from_fields
      fields
      ~(usage_reported : bool option)
      ~(input_tokens : int option)
      ~(output_tokens : int option)
  : string option * string list
  =
  let emitted_reasons = json_string_list_field "usage_anomaly_reasons" fields in
  match json_string_field_opt "usage_trust" fields with
  | Some trust -> Some trust, emitted_reasons
  | None ->
    (match usage_reported with
     | None -> None, []
     | Some false -> Some "missing", []
     | Some true ->
    (
      let reasons = ref [] in
      let add reason =
        if not (List.mem reason !reasons) then reasons := reason :: !reasons
      in
      (match input_tokens with
       | Some n when n < 0 -> add "negative_input_tokens"
       | _ -> ());
      (match output_tokens with
       | Some n when n < 0 -> add "negative_output_tokens"
       | _ -> ());
      (match json_int_field_opt "cache_creation_tokens" fields with
       | Some n when n < 0 -> add "negative_cache_creation_tokens"
       | _ -> ());
      (match json_int_field_opt "cache_read_tokens" fields with
       | Some n when n < 0 -> add "negative_cache_read_tokens"
       | _ -> ());
      (match json_int_field_opt "reasoning_tokens" fields with
       | Some n when n < 0 -> add "negative_reasoning_tokens"
       | _ -> ());
      match List.rev !reasons with
      | [] ->
        (match input_tokens, output_tokens with
         | Some _, Some _ -> Some "trusted", []
         | None, None -> None, []
         | Some _, None | None, Some _ -> Some "partial", [])
      | reasons -> Some "untrusted", reasons))
;;
