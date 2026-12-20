open Json_decode_fields
open Wire_common

module G = Tool_series_summary_graphql_t

let ( let* ) = Result.bind

type activity =
  | Series_idle
  | Series_active of {
      calls : int;
      failures : int;
      deferred : int;
      p95_ms : float;
    }

type bucket = {
  start_unix : float;
  activity : activity;
}

type series = {
  generated_at_unix : float;
  bucket_width : [ `Hour | `Day ];
  utc_offset_min : int;
  buckets : bucket list;
}

type failure_classes = {
  dependency_unavailable : int;
  policy_rejection : int;
  runtime_failure : int;
  workflow_rejection : int;
  operator_cancelled : int;
  unclassified : int;
}

type summary = {
  tool_filter : string option;
  total_calls : int;
  total_failures : int;
  total_deferred : int;
  p50_ms : float option;
  p95_ms : float option;
  failure_classes : failure_classes;
  series : series;
}

let normalized_tool_filter = function
  | Some t ->
      let trimmed = String.trim t in
      if String.equal trimmed "" then None else Some trimmed
  | None -> None

let path ~bucket ~since_hours ?tool () =
  let width =
    match bucket with
    | `Hour -> Tool_series_summary_graphql_t.Width_hour
    | `Day -> Tool_series_summary_graphql_t.Width_day
  in
  Tool_series_summary_graphql_query.get_path ~bucket:width
    ~since_hours:(max 1 since_hours) ~tool_name:(normalized_tool_filter tool)

let valid_counts ~calls ~failures ~deferred =
  calls >= 0 && failures >= 0 && deferred >= 0 && deferred <= calls
  && failures <= calls - deferred

let failure_percent ~calls ~failures ~deferred =
  if not (valid_counts ~calls ~failures ~deferred) || deferred = calls then None
  else Some (100. *. Float.of_int failures /. Float.of_int (calls - deferred))

let valid_latency x = Float.is_finite x && x >= 0.

let bucket (b : G.bucket) =
  if not (Float.is_finite b.start) then Error "invalid tool bucket start"
  else if not (valid_counts ~calls:b.call_count ~failures:b.failure_count ~deferred:b.deferred_count)
  then Error "invalid tool bucket counts"
  else
    let* activity =
      match b.call_count, b.p95_ms with
      | 0, None -> Ok Series_idle
      | 0, Some _ -> Error "an idle bucket cannot have a p95"
      | _, Some p95_ms when valid_latency p95_ms ->
          Ok (Series_active { calls = b.call_count; failures = b.failure_count;
                              deferred = b.deferred_count; p95_ms })
      | _, (Some _ | None) -> Error "an active bucket needs a nonnegative finite p95"
    in
    Ok { start_unix = b.start; activity }

(* Subtracting one row at a time avoids wrapping an invalid sum back into
   the range of valid totals. *)
let buckets (total : G.total) decode rows =
  let rec loop acc calls failures deferred = function
    | [] ->
        if calls = 0 && failures = 0 && deferred = 0 then Ok (List.rev acc)
        else Error "incomplete tool series totals"
    | raw :: rest ->
        match decode raw with
        | Error _ as error -> error
        | Ok row ->
          match bucket row with
          | Error _ as error -> error
          | Ok item ->
              if row.call_count > calls || row.failure_count > failures || row.deferred_count > deferred
              then Error "tool buckets exceed the reported totals"
              else loop (item :: acc) (calls - row.call_count)
                     (failures - row.failure_count) (deferred - row.deferred_count) rest
  in
  match rows with
  | [] -> Error "tool series has no buckets"
  | _ :: _ -> loop [] total.call_count total.failure_count total.deferred_count rows

let check_breakdown ~failures (fc : failure_classes) =
  let rec complete left = function
    | [] -> left = 0
    | n :: rest -> n >= 0 && n <= left && complete (left - n) rest
  in
  if complete failures
       [ fc.dependency_unavailable; fc.policy_rejection; fc.runtime_failure;
         fc.workflow_rejection; fc.operator_cancelled; fc.unclassified ]
  then Ok fc
  else Error "tool failure breakdown disagrees with the failure count"

let failure_classes (total : G.total) =
  let fc = total.failure_classes in
  check_breakdown ~failures:total.failure_count
    { dependency_unavailable = fc.dependency_unavailable;
      policy_rejection = fc.policy_rejection;
      runtime_failure = fc.runtime_failure;
      workflow_rejection = fc.workflow_rejection;
      operator_cancelled = fc.operator_cancelled;
      unclassified = total.failure_unclassified_count }

let check_percentiles ~calls ~pooled p50_ms p95_ms =
  match calls, p50_ms, p95_ms with
  | 0, None, None -> Ok ()
  | 0, _, _ -> Error "an empty tool series cannot have percentiles"
  | n, None, None when n > 0 && pooled -> Ok ()
  | n, Some p50, Some p95 when n > 0 && valid_latency p50 && valid_latency p95 && p50 <= p95 ->
    Ok ()
  | _ -> Error "invalid tool series percentiles"

let summary ~bucket_width ~utc_offset_min ~tool_filter ~generated_at ~total ~decode rows =
  let* buckets = buckets total decode rows in
  let* failure_classes = failure_classes total in
  let* () = check_percentiles ~calls:total.call_count ~pooled:false total.p50_ms total.p95_ms in
  if not (Float.is_finite generated_at) then Error "invalid tool series timestamp"
  else
    Ok { tool_filter; total_calls = total.call_count; total_failures = total.failure_count;
         total_deferred = total.deferred_count; p50_ms = total.p50_ms; p95_ms = total.p95_ms;
         failure_classes;
         series = { generated_at_unix = generated_at; bucket_width; utc_offset_min; buckets } }

(* All leaves in this selection are numbers or null. atdgen also accepts
   quoted numbers. Refuse those before it coerces them, keeping field
   presence, record shape and numeric types in the generated reader. *)
let rec numeric_selection : Yojson.Safe.t -> bool = function
  | `Assoc fields -> List.for_all (fun (_, value) -> numeric_selection value) fields
  | `List items -> List.for_all numeric_selection items
  | `Int _ | `Null -> true
  | `Float f -> Float.is_finite f
  | `Intlit _ | `String _ | `Bool _ -> false

let decode_graphql ~bucket_width ?tool_filter json =
  let* data = Planning_graphql_normalize.extract_data json in
  let* selected = required_object_field data "toolSeries" in
  if not (numeric_selection selected) then Error "invalid scalar in tool series"
  else
    match Tool_series_summary_graphql_j.query_root_of_string (Yojson.Safe.to_string data) with
    | exception (Atdgen_runtime.Oj_run.Error msg | Yojson.Json_error msg) ->
        Error ("tool series GraphQL decode failed: " ^ msg)
    | root ->
        summary ~bucket_width ~utc_offset_min:0
          ~tool_filter:(normalized_tool_filter tool_filter)
          ~generated_at:root.tool_series.generated_at ~total:root.tool_series.total
          ~decode:Result.ok root.tool_series.buckets

let stream_bucket json =
  let* start = required_finite_float json "start" in
  let* call_count = required_int_field json "call_count" in
  let* failure_count = required_int_field json "failure_count" in
  let* deferred_count = required_int_field json "deferred_count" in
  let* p95_ms = required_nullable_float_field json "p95_ms" in
  Ok { G.start; call_count; failure_count; deferred_count; p95_ms }

let stream_total json =
  let* call_count = required_int_field json "call_count" in
  let* failure_count = required_int_field json "failure_count" in
  let* failure_unclassified_count = required_int_field json "failure_unclassified_count" in
  let* deferred_count = required_int_field json "deferred_count" in
  let* p50_ms = required_nullable_float_field json "p50_ms" in
  let* p95_ms = required_nullable_float_field json "p95_ms" in
  let* fc = required_object_field json "failure_classes" in
  let* dependency_unavailable = required_int_field fc "dependency_unavailable" in
  let* policy_rejection = required_int_field fc "policy_rejection" in
  let* runtime_failure = required_int_field fc "runtime_failure" in
  let* workflow_rejection = required_int_field fc "workflow_rejection" in
  let* operator_cancelled = required_int_field fc "operator_cancelled" in
  let failure_classes =
    { G.dependency_unavailable; policy_rejection; runtime_failure; workflow_rejection; operator_cancelled }
  in
  Ok { G.call_count; failure_count; failure_classes; failure_unclassified_count;
       deferred_count; p50_ms; p95_ms }

let decode_stream json =
  let* _, body = unwrap_v2_or_raw json in
  let* generated_at = required_finite_float body "generated_at" in
  let* window = required_object_field body "window" in
  let* width = required_string_field window "bucket" in
  let* bucket_width =
    match width with
    | "hour" -> Ok `Hour
    | "day" -> Ok `Day
    | other -> Error (Printf.sprintf "unknown tool series bucket %S" other)
  in
  let* utc_offset_min = required_int_field window "utc_offset_min" in
  let* tool_filter = required_nullable_nonblank_string_field body "tool" in
  let* total = required_object_field body "total" in
  let* total = stream_total total in
  let* rows = required_list_field body "buckets" in
  summary ~bucket_width ~utc_offset_min ~tool_filter ~generated_at ~total
    ~decode:stream_bucket rows
