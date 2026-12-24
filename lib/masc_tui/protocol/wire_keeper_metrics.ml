open Result.Syntax
open Json_decode_fields
open Wire_common

(* --- Wave 3: Keeper Logs/Metrics & OAuth/GitHub Identity --- *)

let keeper_metrics_path ~keeper =
  Keeper_metrics_graphql_query.get_path ~keeper:(String.trim keeper)

let keeper_sandbox_logs_path ~keeper ?(tail = 200) () =
  Printf.sprintf "/api/v1/gate/keeper-sandbox-logs?name=%s&tail=%d"
    (percent_encode keeper) (max 1 tail)

type keeper_metrics_point = {
  ts_unix : float;
  trace_id : string;
  channel : string;
  latency_ms : int;
  cost_usd : float option;
  work_kind : string;
  tool_call_count : int;
  tools_used : string list;
  message_count : int option;
}

type keeper_metrics_snapshot = {
  keeper : string;
  sample_points : int;
  turn_points : int;
  heartbeat_points : int;
  proactive_points : int;
  tool_call_count : int;
  scanned_rows : int;
  skipped_rows : int;
  top_tools : (string * int) list;
  series : keeper_metrics_point list;
}

type sandbox_log_instance = {
  instance_id : string;
  instance_name : string;
  running : bool option;
  stdout : string;
  stderr : string;
  error : string option;
}

type keeper_sandbox_logs = {
  keeper : string;
  backend : string option;
  state : string;
  reason : string option;
  tail : int;
  instances : sandbox_log_instance list;
}

(* The strings the metrics screen shows for a turn point's channel. *)
let keeper_metrics_channel_token : Keeper_metrics_graphql_t.channel -> string =
  function
  | Reactive -> "turn"
  | Scheduled_autonomous -> "scheduled_autonomous"

let decode_keeper_metrics_point (p : Keeper_metrics_graphql_t.point) =
  let* trace_id = required_text ~what:"keeperMetrics traceId" p.trace_id in
  let* latency_ms = nonnegative ~what:"keeperMetrics latencyMs" p.latency_ms in
  let* tool_call_count =
    nonnegative ~what:"keeperMetrics toolCallCount" p.tool_call_count
  in
  let* message_count =
    match p.message_count with
    | None -> Ok None
    | Some n ->
        Result.map Option.some (nonnegative ~what:"keeperMetrics messageCount" n)
  in
  Ok
    {
      ts_unix = p.ts_unix;
      trace_id;
      channel = keeper_metrics_channel_token p.channel;
      latency_ms;
      cost_usd = p.cost_usd;
      work_kind = p.work_kind;
      tool_call_count;
      tools_used = p.tools_used;
      message_count;
    }

let decode_keeper_metrics_tool (t : Keeper_metrics_graphql_t.tool_count) =
  let* tool = required_text ~what:"keeperMetrics topTools tool" t.tool in
  let* count = nonnegative ~what:"keeperMetrics topTools count" t.count in
  Ok (tool, count)

let decode_keeper_metrics json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_metrics_graphql_t.query_root) =
    try
      Ok
        (Keeper_metrics_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper metrics GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper metrics GraphQL JSON error: " ^ msg)
  in
  let metrics = root.keeper_metrics in
  let summary = metrics.summary in
  let* keeper = required_text ~what:"keeperMetrics keeper" metrics.keeper in
  let* sample_points =
    nonnegative ~what:"keeperMetrics samplePoints" summary.sample_points
  in
  let* turn_points =
    nonnegative ~what:"keeperMetrics turnPoints" summary.turn_points
  in
  let* heartbeat_points =
    nonnegative ~what:"keeperMetrics heartbeatPoints" summary.heartbeat_points
  in
  let* proactive_points =
    nonnegative ~what:"keeperMetrics proactivePoints" summary.proactive_points
  in
  let* tool_call_count =
    nonnegative ~what:"keeperMetrics toolCallCount" summary.tool_call_count
  in
  let* scanned_rows =
    nonnegative ~what:"keeperMetrics scannedRows" metrics.scanned_rows
  in
  let* skipped_rows =
    nonnegative ~what:"keeperMetrics skippedRows" metrics.skipped_rows
  in
  let* top_tools =
    decode_list "topTools" decode_keeper_metrics_tool summary.top_tools
  in
  let* series =
    decode_list "series" decode_keeper_metrics_point metrics.series
  in
  Ok
    {
      keeper;
      sample_points;
      turn_points;
      heartbeat_points;
      proactive_points;
      tool_call_count;
      scanned_rows;
      skipped_rows;
      top_tools;
      series;
    }

let decode_sandbox_log_instance json =
  let instance_id =
    match optional_string_field json "instance_id" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let instance_name =
    match optional_string_field json "instance_name" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> instance_id
  in
  let* running = optional_bool_field json "running" in
  let stdout =
    match optional_string_field json "stdout" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let stderr =
    match optional_string_field json "stderr" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let* error = optional_nonblank_string json "error" in
  Ok { instance_id; instance_name; running; stdout; stderr; error }

let decode_keeper_sandbox_logs json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* backend = optional_nonblank_string body "backend" in
  let state =
    match optional_nonblank_string body "state" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "no_instance"
  in
  let* reason = optional_nonblank_string body "reason" in
  let tail = int_or_0_kc body "tail" in
  let* inst_items = optional_list_field body "instances" in
  let* instances =
    decode_list "instances" decode_sandbox_log_instance inst_items
  in
  Ok { keeper; backend; state; reason; tail; instances }
