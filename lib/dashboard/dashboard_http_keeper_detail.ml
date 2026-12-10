(** Dashboard_http_keeper_detail — the keeper metrics window as the
    dashboard JSON. {!Keeper_metrics_window} counts the rows; this module only
    writes them out. *)

let turn_point_json (point : Keeper_metrics_window.turn_point) : Yojson.Safe.t =
  `Assoc
    [ "ts_unix", `Float point.ts_unix
    ; "trace_id", `String point.trace_id
    ; "channel", `String (Keeper_world_observation.channel_to_string point.channel)
    ; "context_ratio", `Null
    ; "context_tokens", `Null
    ; "context_max", `Null
    ; "context_provenance", `String "unavailable"
    ; ( "context_metrics_unavailable_reason"
      , `String "metrics_row_without_context_measurement" )
    ; "message_count", Json_util.int_opt_to_json point.message_count
    ; "usage", point.usage
    ; "latency_ms", `Int point.latency_ms
    ; "cost_usd", Json_util.float_opt_to_json point.cost_usd
    ; "prompt_fingerprint", point.prompt_fingerprint
    ; "prompt", point.prompt
    ; "ctx_composition", point.ctx_composition
    ; "runtime", point.runtime
    ; "work_kind", `String point.work_kind
    ; "tool_call_count", `Int point.tool_call_count
    ; "tools_used", `List (List.map (fun tool -> `String tool) point.tools_used)
    ; "inference_telemetry", point.inference_telemetry
    ]
;;

let counted_json ~name_key (name, count) : Yojson.Safe.t =
  `Assoc [ name_key, `String name; "count", `Int count ]
;;

let summary_json ~series_points (summary : Keeper_metrics_window.summary) : Yojson.Safe.t =
  let interaction_points = summary.turn_points + summary.proactive_points in
  `Assoc
    [ "sample_points", `Int summary.sample_points
    ; "window_sample_points", `Int summary.sample_points
    ; "turn_points", `Int summary.turn_points
    ; "window_turn_points", `Int summary.turn_points
    ; "heartbeat_points", `Int summary.heartbeat_points
    ; "window_heartbeat_points", `Int summary.heartbeat_points
    ; "proactive_points", `Int summary.proactive_points
    ; "window_proactive_points", `Int summary.proactive_points
    ; "window_interactions", `Int interaction_points
    ; "window_turns", `Int summary.turn_points
    ; "window_series_max_lines", `Int series_points
    ; ( "intervention_share"
      , Json_util.int_ratio_json summary.proactive_points interaction_points )
    ; ( "intervention_per_turn"
      , Json_util.int_ratio_json summary.proactive_points summary.turn_points )
    ; "tool_call_count", `Int summary.tool_call_count
    ; ( "top_work_kinds"
      , `List (List.map (counted_json ~name_key:"kind") summary.top_work_kinds) )
    ; "top_tools", `List (List.map (counted_json ~name_key:"tool") summary.top_tools)
    ]
;;

let window_json ~series_points (window : Keeper_metrics_window.t)
  : Yojson.Safe.t list * Yojson.Safe.t
  =
  List.map turn_point_json window.series, summary_json ~series_points window.summary
;;

let compute_metrics_window ~(parsed_metrics : Yojson.Safe.t list) ~(series_points : int)
  : Yojson.Safe.t list * Yojson.Safe.t
  =
  window_json ~series_points (Keeper_metrics_window.of_rows parsed_metrics)
;;
