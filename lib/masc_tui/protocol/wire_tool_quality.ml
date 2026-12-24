open Wire_common
open Result.Syntax

let tool_quality_path ~window_hours =
  Tool_quality_graphql_query.get_path
    ~window_hours:(Float.of_int (max 1 window_hours))

type tool_quality_tool_row = {
  name : string;
  calls : int;
  success_pct : float;
  avg_ms : float;
  output_truncated_count : int;
  avg_output_chars : float;
}

type tool_quality_rate_row = {
  name : string;
  calls : int;
  success_pct : float;
}

type tool_quality_failure_cat = {
  category : string;
  count : int;
}

type tool_quality_snapshot = {
  generated_at : string;
  sampling_mode : string;
  total : int;
  success : int;
  failure : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  success_rate : float;
  by_tool : tool_quality_tool_row list;
  by_keeper : tool_quality_rate_row list;
  by_runtime : tool_quality_rate_row list;
  failure_categories : tool_quality_failure_cat list;
}

let finite_float ~what value =
  if Float.is_finite value then Ok value
  else Error (Printf.sprintf "%s must be a finite number" what)

let nonnegative_float ~what value =
  let* value = finite_float ~what value in
  if value < 0.0 then Error (Printf.sprintf "%s must not be negative" what)
  else Ok value

let decode_tool_quality_tool_row (row : Tool_quality_graphql_t.tool) =
  let* name = required_text ~what:"toolQuality byTool name" row.name in
  let* calls = nonnegative ~what:"toolQuality byTool calls" row.calls in
  let* success_pct =
    finite_float ~what:"toolQuality byTool successPct" row.success_pct
  in
  let* avg_ms = nonnegative_float ~what:"toolQuality avgMs" row.avg_ms in
  let* output_truncated_count =
    nonnegative ~what:"toolQuality outputTruncatedCount"
      row.output_truncated_count
  in
  let* avg_output_chars =
    nonnegative_float ~what:"toolQuality avgOutputChars" row.avg_output_chars
  in
  Ok
    {
      name;
      calls;
      success_pct;
      avg_ms;
      output_truncated_count;
      avg_output_chars;
    }

let decode_tool_quality_rate_row ~what (row : Tool_quality_graphql_t.rate) =
  let* name = required_text ~what:(what ^ " name") row.name in
  let* calls = nonnegative ~what:(what ^ " calls") row.calls in
  let* success_pct =
    finite_float ~what:(what ^ " successPct") row.success_pct
  in
  Ok ({ name; calls; success_pct } : tool_quality_rate_row)

let decode_tool_quality_failure_cat
    (row : Tool_quality_graphql_t.failure_category) =
  let* category =
    required_text ~what:"toolQuality failureCategories category" row.category
  in
  let* count =
    nonnegative ~what:"toolQuality failureCategories count" row.count
  in
  Ok { category; count }

let tool_quality_sampling_label = function
  | Tool_quality_graphql_t.Recent_n -> "recent_n"
  | Tool_quality_graphql_t.Window_hours -> "window_hours"

let decode_tool_quality json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Tool_quality_graphql_t.query_root) =
    try
      Ok
        (Tool_quality_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("toolQuality GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("toolQuality GraphQL JSON error: " ^ msg)
  in
  let quality = root.tool_quality in
  let* generated_at =
    required_text ~what:"toolQuality generatedAt" quality.generated_at
  in
  let* total = nonnegative ~what:"toolQuality total" quality.total in
  let* success = nonnegative ~what:"toolQuality success" quality.success in
  let* failure = nonnegative ~what:"toolQuality failure" quality.failure in
  let* deferred = nonnegative ~what:"toolQuality deferred" quality.deferred in
  let* unsettled =
    nonnegative ~what:"toolQuality unsettled" quality.unsettled
  in
  let* malformed =
    nonnegative ~what:"toolQuality malformed" quality.malformed
  in
  let* success_rate =
    finite_float ~what:"toolQuality successRate" quality.success_rate
  in
  let* by_tool = map_result decode_tool_quality_tool_row quality.by_tool in
  let* by_keeper =
    map_result
      (decode_tool_quality_rate_row ~what:"toolQuality byKeeper")
      quality.by_keeper
  in
  let* by_runtime =
    map_result
      (decode_tool_quality_rate_row ~what:"toolQuality byRuntime")
      quality.by_runtime
  in
  let* failure_categories =
    map_result decode_tool_quality_failure_cat quality.failure_categories
  in
  Ok
    {
      generated_at;
      sampling_mode = tool_quality_sampling_label quality.sampling;
      total;
      success;
      failure;
      deferred;
      unsettled;
      malformed;
      success_rate;
      by_tool;
      by_keeper;
      by_runtime;
      failure_categories;
    }
