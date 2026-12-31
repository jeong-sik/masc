open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_metrics_path ~keeper =
  Keeper_metrics_graphql_query.get_path ~keeper:(String.trim keeper)

let keeper_sandbox_logs_path ~keeper ?(tail = 200) () =
  Keeper_sandbox_logs_graphql_query.get_path ~keeper:(String.trim keeper)
    ~tail:(Some (max 1 tail))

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

type sandbox_logs_read =
  | Sandbox_logs_ready of keeper_sandbox_logs
  | Sandbox_logs_not_found of string
  | Sandbox_logs_meta_read_failed of string
  | Sandbox_logs_backend_failed of string

let sandbox_logs_state_token :
    Keeper_sandbox_logs_graphql_t.sandbox_logs_state -> string = function
  | State_available -> "available"
  | State_no_instance -> "no_instance"
  | State_no_local_stream -> "no_local_stream"

let sandbox_log_instance_of_graphql
    (inst : Keeper_sandbox_logs_graphql_t.sandbox_log_instance) :
    sandbox_log_instance =
  let instance_id = inst.instance_id in
  let instance_name =
    match nonblank_opt_str (Some inst.instance_name) with
    | Some s -> s
    | None -> instance_id
  in
  {
    instance_id;
    instance_name;
    running = inst.running;
    stdout = inst.stdout;
    stderr = inst.stderr;
    error = nonblank_opt_str inst.error;
  }

let decode_keeper_sandbox_logs_read ~keeper ?(tail = 200) json =
  let* keeper = required_text ~what:"keeperSandboxLogs keeper" keeper in
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_sandbox_logs_graphql_t.query_root) =
    try
      Ok
        (Keeper_sandbox_logs_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper sandbox logs GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper sandbox logs GraphQL JSON error: " ^ msg)
  in
  match root.keeper_sandbox_logs with
  | Keeper_sandbox_logs_graphql_t.KeeperSandboxLogsNotFound { message } ->
      Ok (Sandbox_logs_not_found message)
  | Keeper_sandbox_logs_graphql_t.KeeperSandboxLogsMetaReadFailed { message } ->
      Ok (Sandbox_logs_meta_read_failed message)
  | Keeper_sandbox_logs_graphql_t.KeeperSandboxLogsBackendFailed { message } ->
      Ok (Sandbox_logs_backend_failed message)
  | Keeper_sandbox_logs_graphql_t.KeeperSandboxLogsSnapshot snap ->
      Ok
        (Sandbox_logs_ready
           {
             keeper;
             backend = nonblank_opt_str snap.backend;
             state = sandbox_logs_state_token snap.state;
             reason = nonblank_opt_str snap.reason;
             tail = max 1 tail;
             instances =
               List.map sandbox_log_instance_of_graphql snap.instances;
           })
