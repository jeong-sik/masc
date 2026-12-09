(** Keeper_hooks_agent_core_types — pure cost_status verdict ADT + converters
    extracted from Keeper_hooks_agent_core (2762 LoC godfile).

    See keeper_hooks_agent_core_types.mli for rationale and contract. *)

type tool_outcome =
  | Outcome_ok
  | Outcome_error

let tool_outcome_label = function
  | Outcome_ok -> "ok"
  | Outcome_error -> "error"

(** Keeper-facing telemetry uses a neutral runtime lane.  Concrete
    provider/model identity belongs to AGENT_CORE and lower-level runtime adapters.
    Telemetry lane label = external boundary; redact via SSOT. *)
let runtime_lane_label = Boundary_redaction.to_string Boundary_redaction.runtime_lane_label

let runtime_lane_of_model (_model : string) : string = runtime_lane_label

(** Otel_metric_store + JSON label keys used across keeper_hooks_agent_core.ml call sites.
    Exposed via mli so the rest of the godfile keeps referencing them through
    `include Keeper_hooks_agent_core_types`. *)
let label_keeper = "keeper"
let label_callback = "callback"
let label_tool = "tool"
let label_source = "source"
let label_alias = "alias"
let label_shape = "shape"
let label_model = "model"
let label_provider = "provider"
let label_status = "status"
let label_site = "site"
let label_reason = "reason"
let label_outcome = "outcome"
let label_stop_reason = "stop_reason"
let label_keeper_name = "keeper_name"
let key_input_tokens = "input_tokens"
let key_output_tokens = "output_tokens"
let key_cost_usd = "cost_usd"
let key_cost_status = "cost_status"
let key_cost_status_reason = "cost_status_reason"
let key_cost_usd_source = "cost_usd_source"
let key_reason = "reason"
let key_provider = "provider"
let key_source = "source"
let key_type = "type"
let key_turn = "turn"
let key_model_used = "model_used"
let key_tool_calls_made = "tool_calls_made"
let key_total_turns = "total_turns"
let key_keeper_turn_id = "keeper_turn_id"
let key_scope = "scope"
let key_slots = "slots"
let key_ts_unix = "ts_unix"
let key_name = "name"
let key_active = "active"
let key_cache_read_tokens = "cache_read_tokens"
let key_cache_creation_tokens = "cache_creation_tokens"
let key_cache_n = "cache_n"
let key_prompt_n = "prompt_n"
let callback_label_after_turn_sse_broadcast = "after_turn_sse_broadcast"
let callback_label_post_tool_log_write = "post_tool_log_write"
let callback_label_on_tool_executed = "on_tool_executed"
let callback_label_on_error = "on_error"
let callback_label_on_tool_error = "on_tool_error"

type cost_status =
  | Cost_reported
  | Cost_known_free
  | Cost_no_tokens
  | Cost_usage_missing
  | Cost_runtime_unknown
  | Cost_agent_core_cost_unreported

let cost_label_reported = "reported"
let cost_label_known_free = "known_free"
let cost_label_no_tokens = "no_tokens"
let cost_label_usage_missing = "missing_usage"
let cost_label_runtime_unknown = "runtime_unknown"
let cost_label_agent_core_cost_unreported = "agent_core_cost_unreported"

let cost_reason_reported = "agent_core_reported_cost"
let cost_reason_known_free = "known_structurally_unmetered_or_zero_price"
let cost_reason_no_tokens = "no_billable_tokens"
let cost_reason_usage_missing = "usage_missing"
let cost_reason_runtime_unknown = "runtime_unknown"
let cost_reason_agent_core_cost_unreported = "agent_core_cost_unreported"

let cost_status_to_string = function
  | Cost_reported -> cost_label_reported
  | Cost_known_free -> cost_label_known_free
  | Cost_no_tokens -> cost_label_no_tokens
  | Cost_usage_missing -> cost_label_usage_missing
  | Cost_runtime_unknown -> cost_label_runtime_unknown
  | Cost_agent_core_cost_unreported -> cost_label_agent_core_cost_unreported

let cost_status_reason = function
  | Cost_reported -> cost_reason_reported
  | Cost_known_free -> cost_reason_known_free
  | Cost_no_tokens -> cost_reason_no_tokens
  | Cost_usage_missing -> cost_reason_usage_missing
  | Cost_runtime_unknown -> cost_reason_runtime_unknown
  | Cost_agent_core_cost_unreported -> cost_reason_agent_core_cost_unreported

let cost_status_for_event
    ~(runtime_unknown : bool)
    ~(runtime_unmetered : bool)
    ~(usage_missing : bool)
    ~(input_tokens : int)
    ~(output_tokens : int)
    ~(cost_usd : float) =
  if usage_missing then Cost_usage_missing
  else if Float.compare cost_usd 0.0 <> 0 then Cost_reported
  else if input_tokens = 0 && output_tokens = 0 then Cost_no_tokens
  else if runtime_unmetered then Cost_known_free
  else if runtime_unknown then Cost_runtime_unknown
  else Cost_agent_core_cost_unreported

let redacts_inference_telemetry_key key =
  match String.lowercase_ascii (String.trim key) with
  | "provider"
  | "provider_id"
  | "provider_kind"
  | "provider_name"
  | "upstream_provider"
  | "model"
  | "model_id"
  | "canonical_model_id"
  | "default_model"
  | "discovered_model"
  | "system_fingerprint" -> true
  | _ -> false

let rec redact_inference_telemetry_json = function
  | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if redacts_inference_telemetry_key key then (key, `Null)
              else (key, redact_inference_telemetry_json value))
           fields)
  | `List values -> `List (List.map redact_inference_telemetry_json values)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value ->
      value

let inference_telemetry_to_runtime_json telemetry =
  telemetry
  |> Agent_core.Types.inference_telemetry_to_yojson
  |> redact_inference_telemetry_json

(* [None] is "the provider reported no window", which is not the same claim as
   a window of zero. The turn log line renders the two the same way when this
   collapses to an int, and it shares that line with [cache_n] / [prompt_n],
   which already render an absent reading as ["-"]. *)
let context_max_of_telemetry
    (telemetry : Agent_core.Types.inference_telemetry option) =
  match telemetry with
  | Some { effective_context_window = Some n; _ } when n > 0 -> Some n
  | _ -> None

type thinking_log_summary =
  { thinking_present : bool
  ; thinking_blocks : int
  ; thinking_chars : int
  ; redacted_thinking_blocks : int
  ; thinking_kind : string
  }

let summarize_thinking_blocks content =
  (* F2 canonical projection consumption: delegate block counting to the AGENT_CORE
     [Response_shape.summarize_blocks] (exhaustive per-variant fold) instead of
     re-iterating with a [_ -> ()] catch-all that silently drops a new
     thinking-bearing content_block variant. MASC keeps only the policy shaping
     (thinking_present + thinking_kind classifier). The leading qualified field
     anchors the pattern to [Response_shape.t] to disambiguate the shared
     thinking_* field names. *)
  let { Agent_core.Response_shape.thinking_blocks
      ; thinking_chars
      ; redacted_thinking_blocks
      ; _
      } =
    Agent_core.Response_shape.summarize_blocks content
  in
  let thinking_kind =
    match thinking_blocks > 0, redacted_thinking_blocks > 0 with
    | false, false -> "none"
    | true, false -> "thinking"
    | false, true -> "redacted"
    | true, true -> "mixed"
  in
  { thinking_present = thinking_blocks > 0 || redacted_thinking_blocks > 0
  ; thinking_blocks
  ; thinking_chars
  ; redacted_thinking_blocks
  ; thinking_kind
  }

(* The two highest-volume keeper lines are rendered here, away from the hook
   closure, so a test can assert the assembled text: which fields a lane
   without llama-server timings leaves out, when the thinking counters ride
   along, and that a successful tool call carries no failure fields. A field
   the lane did not report is absent rather than a placeholder (2026-09-09). *)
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

let turn_log_line (f : turn_log_fields) =
  let tok_s = Printf.sprintf "%.1f" in
  (* [thinking_kind=none] already says there were no blocks, so the counters
     ride only on a turn that had some, and the redacted count only when it is
     non-zero. *)
  let thinking_fields =
    if f.thinking.thinking_present then
      [ Log.Kv.int "thinking_blocks" f.thinking.thinking_blocks
      ; Log.Kv.int "thinking_chars" f.thinking.thinking_chars
      ; Log.Kv.opt_map "redacted_thinking_blocks" string_of_int
          (if f.thinking.redacted_thinking_blocks > 0
           then Some f.thinking.redacted_thinking_blocks
           else None)
      ]
    else []
  in
  Log.Kv.render
    ([ Log.Kv.int "turn" f.turn
     ; Log.Kv.int "total_turns" f.total_turns
     ; Log.Kv.str "runtime_lane" f.runtime_lane
     ; Log.Kv.int "tokens" f.tokens
     ; Log.Kv.opt_map "context_window" string_of_int f.context_window
     ; Log.Kv.opt_map "wall_tok_s" tok_s f.wall_tok_s
     ; Log.Kv.opt_map "prompt_tok_s" tok_s f.prompt_tok_s
     ; Log.Kv.opt_map "decode_tok_s" tok_s f.decode_tok_s
     ; Log.Kv.opt_map "cache_n" string_of_int f.cache_n
     ; Log.Kv.opt_map "prompt_n" string_of_int f.prompt_n
     ; Log.Kv.opt_map "latency_ms" string_of_int f.latency_ms
     ; Log.Kv.str "thinking_kind" f.thinking.thinking_kind
     ]
     @ thinking_fields)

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

(* [source] is the file the tool's definition was read from; a built-in ships
   none, so the field is absent, which is itself the answer. [failed_params]
   and [error_preview] exist only on the failure path. *)
let tool_call_log_line ~keeper_name (f : tool_call_log_fields) =
  Printf.sprintf "keeper:%s tool_call %s" keeper_name
    (Log.Kv.render
       [ Log.Kv.str "tool" f.tool
       ; Log.Kv.opt "source" f.source
       ; Log.Kv.str "params" ("[" ^ f.params ^ "]")
       ; Log.Kv.str "input_shape" ("[" ^ f.input_shape ^ "]")
       ; Log.Kv.str "outcome" f.outcome
       ; Log.Kv.int "out_len" f.out_len
       ; Log.Kv.opt "failed_params" f.failed_params
       ; Log.Kv.opt "error_preview" f.error_preview
       ])

type tool_execution_summary =
  { tool_name : string
  ; provider : string
  ; outcome : tool_outcome
  ; duration_ms : float
  }

let tool_execution_summary ~tool_name ~model ~success ~duration_ms :
    tool_execution_summary =
  { tool_name
  ; provider = runtime_lane_of_model model
  ; outcome = if success then Outcome_ok else Outcome_error
  ; duration_ms = max 0.0 duration_ms
  }

let usage_has_tokens (usage : Agent_core.Types.api_usage) =
  usage.input_tokens > 0
  || usage.output_tokens > 0
  || usage.cache_creation_input_tokens > 0
  || usage.cache_read_input_tokens > 0

let current_keeper_model _meta =
  runtime_lane_label

let stop_reason_to_label = Agent_core.Types.stop_reason_to_metric_label
let zero_usage = Agent_core.Types.zero_api_usage

let telemetry_has_canonical_model_id
    (telemetry : Agent_core.Types.inference_telemetry option) =
  match telemetry with
  | Some { canonical_model_id = Some id; _ } -> String.trim id <> ""
  | Some _ | None -> false

let canonical_model_id_of_telemetry
    (telemetry : Agent_core.Types.inference_telemetry option) =
  match telemetry with
  | Some { canonical_model_id = Some id; _ } ->
      let trimmed = String.trim id in
      if trimmed <> "" then Some trimmed else None
  | Some _ | None -> None

let is_runtime_selector_alias model =
  let trimmed = String.trim model |> String.lowercase_ascii in
  let leaf =
    match String.rindex_opt trimmed ':' with
    | None -> trimmed
    | Some idx when idx >= String.length trimmed - 1 -> ""
    | Some idx ->
        String.sub trimmed (idx + 1) (String.length trimmed - idx - 1)
        |> String.trim
  in
  String.equal leaf "auto"

let ms_per_second = 1000.0

let cost_source_unmetered_provider = "unmetered_provider"
let cost_source_computed = "computed"

let agent_core_reported_cost (usage : Agent_core.Types.api_usage) : float =
  match usage.cost_usd with
  | Some cost -> cost
  | None -> 0.0
