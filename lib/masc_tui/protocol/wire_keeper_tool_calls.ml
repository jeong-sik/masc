open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_tool_stats_path ~keeper ?(window_hours = 24) () =
  Keeper_tool_stats_graphql_query.get_path ~keeper:(String.trim keeper)
    ~window_hours:(max 1 (min 168 window_hours))

let tool_call_lookup_ids = function
  | None -> None
  | Some ids ->
      let rec loop seen acc = function
        | [] -> List.rev acc
        | id :: rest ->
            let s = String.trim id in
            if String.equal s "" || List.mem s seen then loop seen acc rest
            else loop (s :: seen) (s :: acc) rest
      in
      (match loop [] [] ids with [] -> None | deduped -> Some deduped)

let keeper_tool_calls_path ~keeper ?(limit = 50) ?execution_ids () =
  match tool_call_lookup_ids execution_ids with
  | Some execution_ids ->
      Keeper_tool_call_lookup_graphql_query.get_path
        ~keeper:(String.trim keeper) ~execution_ids
  | None ->
      Keeper_tool_calls_graphql_query.get_path ~keeper:(String.trim keeper)
        ~limit:(max 1 (min 200 limit))

let keeper_tool_result_path ~keeper ~execution_id ?offset ?max_bytes ?source_id
    () =
  let params =
    [ "execution_id=" ^ percent_encode execution_id ]
    @ (match offset with
       | Some n when n > 0 -> [ Printf.sprintf "offset=%d" n ]
       | Some _ | None -> [])
    @ (match max_bytes with
       | Some n when n > 0 -> [ Printf.sprintf "max_bytes=%d" n ]
       | Some _ | None -> [])
    @
    match source_id with
    | Some s when not (String.equal (String.trim s) "") ->
        [ "source_id=" ^ percent_encode (String.trim s) ]
    | Some _ | None -> []
  in
  Printf.sprintf "/api/v1/keepers/%s/tool-result?%s" (percent_encode keeper)
    (String.concat "&" params)

(* --- Per-Keeper Tool Stats, Calls & Result --- *)

type keeper_tool_stat_row = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  deferred_count : int;
  unknown_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type keeper_tool_hourly_bucket = {
  hour : string;
  call_count : int;
  error_count : int;
  deferred_count : int;
  unknown_count : int;
}

type keeper_tool_stats = {
  keeper : string;
  window_hours : int;
  total_entries : int;
  health : string option;
  stale_reason : string option;
  tools : keeper_tool_stat_row list;
  timeline : keeper_tool_hourly_bucket list;
}

let decode_tool_stat_row (t : Keeper_tool_stats_graphql_t.tool) =
  let* name = required_text ~what:"keeperToolStats tool name" t.name in
  let* call_count =
    nonnegative ~what:"keeperToolStats callCount" t.call_count
  in
  let* success_count =
    nonnegative ~what:"keeperToolStats successCount" t.success_count
  in
  let* failure_count =
    nonnegative ~what:"keeperToolStats failureCount" t.failure_count
  in
  let* deferred_count =
    nonnegative ~what:"keeperToolStats deferredCount" t.deferred_count
  in
  let* unknown_count =
    nonnegative ~what:"keeperToolStats unknownCount" t.unknown_count
  in
  let* () =
    if call_count - success_count - failure_count - deferred_count = unknown_count
    then Ok () else Error "keeperToolStats outcomes disagree with callCount"
  in
  let* avg_duration_ms =
    nonnegative ~what:"keeperToolStats avgDurationMs" t.avg_duration_ms
  in
  let* p95_duration_ms =
    nonnegative ~what:"keeperToolStats p95DurationMs" t.p95_duration_ms
  in
  let* max_duration_ms =
    nonnegative ~what:"keeperToolStats maxDurationMs" t.max_duration_ms
  in
  Ok
    {
      name;
      call_count;
      success_count;
      failure_count;
      deferred_count;
      unknown_count;
      avg_duration_ms;
      p95_duration_ms;
      max_duration_ms;
      last_used_at = t.last_used_at;
    }

let decode_hourly_bucket (b : Keeper_tool_stats_graphql_t.bucket) =
  let* hour = required_text ~what:"keeperToolStats hour" b.hour in
  let* call_count =
    nonnegative ~what:"keeperToolStats bucket callCount" b.call_count
  in
  let* error_count =
    nonnegative ~what:"keeperToolStats errorCount" b.error_count
  in
  let* deferred_count =
    nonnegative ~what:"keeperToolStats deferredCount" b.deferred_count
  in
  let* unknown_count =
    nonnegative ~what:"keeperToolStats unknownCount" b.unknown_count
  in
  if call_count - error_count - deferred_count < unknown_count
  then Error "keeperToolStats hourly outcomes exceed callCount"
  else Ok { hour; call_count; error_count; deferred_count; unknown_count }

let decode_keeper_tool_stats json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_stats_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_stats_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper tool stats GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper tool stats GraphQL JSON error: " ^ msg)
  in
  let stats = root.keeper_tool_stats in
  let* keeper = required_text ~what:"keeperToolStats keeper" stats.keeper in
  let* window_hours =
    nonnegative ~what:"keeperToolStats windowHours" stats.window_hours
  in
  let* total_entries =
    nonnegative ~what:"keeperToolStats totalEntries" stats.total_entries
  in
  let* tools = decode_list "tools" decode_tool_stat_row stats.tools in
  let* timeline = decode_list "timeline" decode_hourly_bucket stats.timeline in
  Ok
    {
      keeper;
      window_hours;
      total_entries;
      health = nonblank_text stats.health;
      stale_reason = Option.bind stats.stale_reason nonblank_text;
      tools;
      timeline;
    }

type tool_file_target = {
  path : string;  (** Relative to the Keeper's workspace root. *)
  lines : (int * int) option;  (** Touched lines, 1-based inclusive. *)
}

type tool_call_outcome =
  | Succeeded
  | Deferred
  | Failed
  | Unsettled
  | Malformed

type tool_failure_class =
  | Dependency_unavailable
  | Policy_rejection
  | Runtime_failure
  | Workflow_rejection
  | Operator_cancelled

type tool_execution_mode =
  | Concurrent
  | Serial

type tool_call_entry = {
  ts_unix : float;
  tool : string;
  execution_id : string option;
  tool_use_id : string option;
  turn_kind : string option;
  duration_ms : float option;
  outcome : tool_call_outcome;
  failure_class : tool_failure_class option;
  execution_mode : tool_execution_mode option;
  batch_index : int option;
  batch_size : int option;
  definition_source : string option;
  input : Yojson.Safe.t;
  output : string;
  original_bytes : int option;
  truncated_to : int option;
  file_target : tool_file_target option;
      (** The file a filesystem tool resolved when it ran; [None] for other
          tools. *)
}

type keeper_tool_calls_page = {
  keeper : string;
  count : int;
  health : string option;
  stale_reason : string option;
  entries : tool_call_entry list;
}

let tool_call_outcome_label = function
  | Succeeded -> "completed"
  | Deferred -> "deferred"
  | Failed -> "failed"
  | Unsettled -> "unsettled"
  | Malformed -> "malformed"

let tool_failure_class_label = function
  | Dependency_unavailable -> "dependency_unavailable"
  | Policy_rejection -> "policy_rejection"
  | Runtime_failure -> "runtime_failure"
  | Workflow_rejection -> "workflow_rejection"
  | Operator_cancelled -> "operator_cancelled"

let tool_execution_mode_label = function
  | Concurrent -> "concurrent"
  | Serial -> "serial"

let tool_call_outcome_of_graphql = function
  | Keeper_tool_calls_graphql_t.SUCCEEDED -> Succeeded
  | Keeper_tool_calls_graphql_t.DEFERRED -> Deferred
  | Keeper_tool_calls_graphql_t.FAILED -> Failed
  | Keeper_tool_calls_graphql_t.UNSETTLED -> Unsettled
  | Keeper_tool_calls_graphql_t.MALFORMED -> Malformed

let tool_failure_class_of_graphql = function
  | Keeper_tool_calls_graphql_t.DEPENDENCY_UNAVAILABLE -> Dependency_unavailable
  | Keeper_tool_calls_graphql_t.POLICY_REJECTION -> Policy_rejection
  | Keeper_tool_calls_graphql_t.RUNTIME_FAILURE -> Runtime_failure
  | Keeper_tool_calls_graphql_t.WORKFLOW_REJECTION -> Workflow_rejection
  | Keeper_tool_calls_graphql_t.OPERATOR_CANCELLED -> Operator_cancelled

let tool_execution_mode_of_graphql = function
  | Keeper_tool_calls_graphql_t.CONCURRENT -> Concurrent
  | Keeper_tool_calls_graphql_t.SERIAL -> Serial

let tool_call_outcome_of_lookup = function
  | Keeper_tool_call_lookup_graphql_t.SUCCEEDED -> Succeeded
  | Keeper_tool_call_lookup_graphql_t.DEFERRED -> Deferred
  | Keeper_tool_call_lookup_graphql_t.FAILED -> Failed
  | Keeper_tool_call_lookup_graphql_t.UNSETTLED -> Unsettled
  | Keeper_tool_call_lookup_graphql_t.MALFORMED -> Malformed

let tool_failure_class_of_lookup = function
  | Keeper_tool_call_lookup_graphql_t.DEPENDENCY_UNAVAILABLE -> Dependency_unavailable
  | Keeper_tool_call_lookup_graphql_t.POLICY_REJECTION -> Policy_rejection
  | Keeper_tool_call_lookup_graphql_t.RUNTIME_FAILURE -> Runtime_failure
  | Keeper_tool_call_lookup_graphql_t.WORKFLOW_REJECTION -> Workflow_rejection
  | Keeper_tool_call_lookup_graphql_t.OPERATOR_CANCELLED -> Operator_cancelled

let tool_execution_mode_of_lookup = function
  | Keeper_tool_call_lookup_graphql_t.CONCURRENT -> Concurrent
  | Keeper_tool_call_lookup_graphql_t.SERIAL -> Serial

let tool_file_target_of_lines ~path ~lines =
  let* path = required_text ~what:"keeperToolCalls fileTarget.path" path in
  let* lines =
    match lines with
    | None -> Ok None
    | Some (start_line, end_line) ->
        if start_line >= 1 && end_line >= start_line then
          Ok (Some (start_line, end_line))
        else
          Error
            (Printf.sprintf "file_target lines %d..%d are not a 1-based range"
               start_line end_line)
  in
  Ok { path; lines }

(* The two reads select the same call fields from two atdgen modules, so each
   record type is its own; this builds the one entry both decode to. *)
let tool_call_entry_of_fields ~ts ~tool ~execution_id ~tool_use_id ~turn_kind
    ~duration_ms ~outcome ~failure_class ~execution_mode ~batch_index
    ~batch_size ~definition_source ~input_json ~output ~result_bytes
    ~truncated_to ~file_target =
  let* tool = required_text ~what:"keeperToolCalls tool" tool in
  let* input =
    try Ok (Yojson.Safe.from_string input_json)
    with Yojson.Json_error msg ->
      Error ("keeperToolCalls inputJson is not JSON: " ^ msg)
  in
  Ok
    {
      ts_unix = ts;
      tool;
      execution_id = Option.bind execution_id nonblank_text;
      tool_use_id = Option.bind tool_use_id nonblank_text;
      turn_kind = Option.bind turn_kind nonblank_text;
      duration_ms;
      outcome;
      failure_class;
      execution_mode;
      batch_index;
      batch_size;
      definition_source = Option.bind definition_source nonblank_text;
      input;
      output;
      original_bytes = result_bytes;
      truncated_to;
      file_target;
    }

let decode_page_call (c : Keeper_tool_calls_graphql_t.call) =
  let* file_target =
    match c.file_target with
    | None -> Ok None
    | Some target ->
        Result.map Option.some
          (tool_file_target_of_lines ~path:target.path
             ~lines:
               (Option.map
                  (fun (l : Keeper_tool_calls_graphql_t.line_range) ->
                    (l.start_line, l.end_line))
                  target.lines))
  in
  tool_call_entry_of_fields ~ts:c.ts ~tool:c.tool ~execution_id:c.execution_id
    ~tool_use_id:c.tool_use_id ~turn_kind:c.turn_kind
    ~duration_ms:c.duration_ms
    ~outcome:(tool_call_outcome_of_graphql c.outcome)
    ~failure_class:(Option.map tool_failure_class_of_graphql c.failure_class)
    ~execution_mode:(Option.map tool_execution_mode_of_graphql c.execution_mode)
    ~batch_index:c.batch_index ~batch_size:c.batch_size
    ~definition_source:c.definition_source ~input_json:c.input_json
    ~output:c.output ~result_bytes:c.result_bytes ~truncated_to:c.truncated_to
    ~file_target

let decode_lookup_call (c : Keeper_tool_call_lookup_graphql_t.call) =
  let* file_target =
    match c.file_target with
    | None -> Ok None
    | Some target ->
        Result.map Option.some
          (tool_file_target_of_lines ~path:target.path
             ~lines:
               (Option.map
                  (fun (l : Keeper_tool_call_lookup_graphql_t.line_range) ->
                    (l.start_line, l.end_line))
                  target.lines))
  in
  tool_call_entry_of_fields ~ts:c.ts ~tool:c.tool ~execution_id:c.execution_id
    ~tool_use_id:c.tool_use_id ~turn_kind:c.turn_kind
    ~duration_ms:c.duration_ms
    ~outcome:(tool_call_outcome_of_lookup c.outcome)
    ~failure_class:(Option.map tool_failure_class_of_lookup c.failure_class)
    ~execution_mode:(Option.map tool_execution_mode_of_lookup c.execution_mode)
    ~batch_index:c.batch_index ~batch_size:c.batch_size
    ~definition_source:c.definition_source ~input_json:c.input_json
    ~output:c.output ~result_bytes:c.result_bytes ~truncated_to:c.truncated_to
    ~file_target

(* Newest first, so the latest calls appear at the top. *)
let newest_first entries =
  List.sort
    (fun (a : tool_call_entry) (b : tool_call_entry) ->
      Float.compare b.ts_unix a.ts_unix)
    entries

let decode_keeper_tool_calls json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_calls_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_calls_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper tool calls GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper tool calls GraphQL JSON error: " ^ msg)
  in
  let page = root.keeper_tool_calls in
  let* keeper = required_text ~what:"keeperToolCalls keeper" page.keeper in
  let* count = nonnegative ~what:"keeperToolCalls count" page.count in
  let* entries = decode_list "calls" decode_page_call page.calls in
  Ok
    {
      keeper;
      count;
      health = nonblank_text page.health;
      stale_reason = Option.bind page.stale_reason nonblank_text;
      entries = newest_first entries;
    }

(* The lookup answers the calls of the named execution ids and nothing about
   the Keeper's source, so the page carries no health. *)
let decode_keeper_tool_call_lookup ~keeper json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_call_lookup_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_call_lookup_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper tool call lookup GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper tool call lookup GraphQL JSON error: " ^ msg)
  in
  let* entries =
    decode_list "calls" decode_lookup_call root.keeper_tool_calls_by_execution_ids
  in
  Ok
    {
      keeper;
      count = List.length entries;
      health = None;
      stale_reason = None;
      entries = newest_first entries;
    }

type tool_result_unavailable =
  | Turn_untraced
  | Original_not_retained

let tool_result_unavailable_say = function
  | Turn_untraced ->
      Masc_tui_core.Say.make ~ko:"이 호출이 든 턴이 원본 기록 없이 끝났습니다"
        ~en:"The call's turn ended without a raw trace"
  | Original_not_retained ->
      Masc_tui_core.Say.make ~ko:"저장소에 이 원본이 더 이상 없습니다"
        ~en:"The stored original is no longer retained"

type tool_result_response =
  | Tool_result_pending
  | Tool_result_unavailable of tool_result_unavailable
  | Tool_result_page of {
      keeper : string;
      execution_id : string;
      source_id : string;
      body_sha256 : string;
      recorded_bytes : int;
      is_error : bool;
      offset : int;
      next_offset : int;
      total_bytes : int;
      eof : bool;
      content : string;
      encoding : string;
    }

let decode_tool_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* execution_id = required_nonblank_string body "execution_id" in
  let* state = required_nonblank_string body "state" in
  match state with
  | "pending" -> Ok Tool_result_pending
  | "unavailable" -> (
      let* reason = required_string_field body "reason" in
      match reason with
      | "turn_untraced" -> Ok (Tool_result_unavailable Turn_untraced)
      | "original_not_retained" ->
          Ok (Tool_result_unavailable Original_not_retained)
      | other -> Error ("unknown tool result unavailable reason: " ^ other))
  | "page" ->
      let* source_id = required_nonblank_string body "source_id" in
      let* body_sha256 = required_nonblank_string body "body_sha256" in
      let* recorded_bytes =
        required_nonnegative_int_field body "recorded_bytes"
      in
      let* is_error = required_bool_field body "is_error" in
      let* page = required_object_field body "page" in
      let* offset = required_nonnegative_int_field page "offset" in
      let* next_offset = required_nonnegative_int_field page "next_offset" in
      let* total_bytes = required_nonnegative_int_field page "total_bytes" in
      let* eof = required_bool_field page "eof" in
      let* content = required_string_field page "content" in
      let* encoding = required_nonblank_string page "encoding" in
      Ok
        (Tool_result_page
           {
             keeper;
             execution_id;
             source_id;
             body_sha256;
             recorded_bytes;
             is_error;
             offset;
             next_offset;
             total_bytes;
             eof;
             content;
             encoding;
           })
  | other -> Error ("unknown tool-result state: " ^ other)

let max_unfold_depth = 4
let max_unfold_string_bytes = 131_072
let max_unfold_calls = 64

let unfold_json_strings (json : Yojson.Safe.t) : Yojson.Safe.t =
  let remaining = ref max_unfold_calls in
  let rec go ~depth (node : Yojson.Safe.t) : Yojson.Safe.t =
    if depth <= 0 || !remaining <= 0 then node
    else
      match node with
      | `Assoc fields ->
          `Assoc (List.map (fun (k, v) -> (k, go ~depth:(depth - 1) v)) fields)
      | `List items -> `List (List.map (go ~depth:(depth - 1)) items)
      | `String text ->
          let trimmed = String.trim text in
          let len = String.length trimmed in
          if
            len >= 2
            && len <= max_unfold_string_bytes
            && !remaining > 0
            && (Char.equal trimmed.[0] '{' || Char.equal trimmed.[0] '[')
          then begin
            decr remaining;
            match Yojson.Safe.from_string trimmed with
            | (`Assoc _ | `List _) as doc -> go ~depth:(depth - 1) doc
            | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
                node
            | exception Yojson.Json_error _ -> node
          end
          else node
      | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> node
  in
  go ~depth:max_unfold_depth json
