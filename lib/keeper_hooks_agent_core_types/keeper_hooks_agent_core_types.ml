(** Keeper_hooks_agent_core_types — pure cost_status verdict ADT + converters
    extracted from Keeper_hooks_agent_core (2762 LoC godfile).

    See keeper_hooks_agent_core_types.mli for rationale and contract. *)

let tool_outcome_label = function
  | Tool_measurement.Completed -> "ok"
  | Tool_measurement.Deferred -> "deferred"
  | Tool_measurement.Failed -> "error"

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
let key_provider = "provider"
let key_type = "type"
let key_turn = "turn"
let key_model_used = "model_used"
let key_tool_calls_made = "tool_calls_made"
let key_total_turns = "total_turns"
let key_keeper_turn_id = "keeper_turn_id"
let key_ts_unix = "ts_unix"
let key_name = "name"
let key_cache_read_tokens = "cache_read_tokens"
let key_cache_creation_tokens = "cache_creation_tokens"
let key_cache_n = "cache_n"
let key_prompt_n = "prompt_n"
let callback_label_post_tool_log_write = "post_tool_log_write"
let callback_label_on_tool_executed = "on_tool_executed"
let callback_label_on_error = "on_error"
let callback_label_on_tool_error = "on_tool_error"

type charge = Valid_charge of float | Missing_charge | Invalid_charge

let charge = function
  | None -> Missing_charge
  | Some amount when Float.is_finite amount && amount >= 0. -> Valid_charge amount
  | Some _ -> Invalid_charge

type cost_status =
  | Cost_reported
  | Cost_no_tokens
  | Cost_usage_missing
  | Cost_agent_core_cost_unreported

let cost_label_reported = "reported"
let cost_label_no_tokens = "no_tokens"
let cost_label_usage_missing = "missing_usage"
let cost_label_agent_core_cost_unreported = "agent_core_cost_unreported"

let cost_reason_reported = "agent_core_reported_cost"
let cost_reason_no_tokens = "no_billable_tokens"
let cost_reason_usage_missing = "usage_missing"
let cost_reason_agent_core_cost_unreported = "agent_core_cost_unreported"

let cost_status_to_string = function
  | Cost_reported -> cost_label_reported
  | Cost_no_tokens -> cost_label_no_tokens
  | Cost_usage_missing -> cost_label_usage_missing
  | Cost_agent_core_cost_unreported -> cost_label_agent_core_cost_unreported

let cost_status_reason = function
  | Cost_reported -> cost_reason_reported
  | Cost_no_tokens -> cost_reason_no_tokens
  | Cost_usage_missing -> cost_reason_usage_missing
  | Cost_agent_core_cost_unreported -> cost_reason_agent_core_cost_unreported

(* [cost_usd] is what the usage record carried: [Some 0.0] is a cost of zero
   (a free model, a subscription call inside its limits, or a zero price in
   the catalog), [None] is a record with no cost field at all. The two are not
   the same fact, so a zero never stands in for an absent cost here. *)
let cost_status_for_event ~usage_missing ~pricing_issues ~(usage : Agent_core.Types.api_usage) =
  let no_tokens =
    usage.input_tokens = 0 && usage.output_tokens = 0
    && usage.cache_creation_input_tokens = 0 && usage.cache_read_input_tokens = 0
  in
  if usage_missing then Cost_usage_missing
  else
    match charge usage.cost_usd with
    | Invalid_charge -> Cost_agent_core_cost_unreported
    | Valid_charge amount when amount > 0. -> Cost_reported
    | Valid_charge _ -> if no_tokens then Cost_no_tokens else Cost_reported
    | Missing_charge ->
        if no_tokens && pricing_issues = [] then Cost_no_tokens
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
  ; thinking_bytes : int
  ; thinking_codepoints : int option
  ; redacted_thinking_blocks : int
  ; thinking_kind : string
  }

let thinking_of_shape (shape : Agent_core.Response_shape.t) =
  let { Agent_core.Response_shape.thinking_blocks
      ; thinking_bytes
      ; thinking_codepoints
      ; redacted_thinking_blocks
      ; _
      } = shape in
  let thinking_kind =
    match thinking_blocks > 0, redacted_thinking_blocks > 0 with
    | false, false -> "none"
    | true, false -> "thinking"
    | false, true -> "redacted"
    | true, true -> "mixed"
  in
  { thinking_present = thinking_blocks > 0 || redacted_thinking_blocks > 0
  ; thinking_blocks
  ; thinking_bytes
  ; thinking_codepoints
  ; redacted_thinking_blocks
  ; thinking_kind
  }

let summarize_thinking_blocks content =
  Agent_core.Response_shape.summarize_blocks content |> thinking_of_shape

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
      ; Log.Kv.int "thinking_bytes" f.thinking.thinking_bytes
      ; Log.Kv.opt_map "thinking_codepoints" string_of_int f.thinking.thinking_codepoints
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
  ; outcome : Tool_measurement.disposition
  ; duration_ms : float
  }

let tool_execution_summary ~tool_name ~model ~disposition ~duration_ms :
    tool_execution_summary =
  { tool_name
  ; provider = runtime_lane_of_model model
  ; outcome = disposition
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

let cost_source_reported_zero = "reported_zero"
let cost_source_computed = "computed"
