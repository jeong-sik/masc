open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let models_chart_window_minutes = 1440
let models_chart_bucket_minutes = 60

let models_metrics_path ~window_minutes ~bucket_minutes =
  Models_metrics_graphql_query.get_path ~window_minutes:(max 1 window_minutes)
    ~bucket_minutes:(max 0 bucket_minutes)

let models_metrics_stream_path =
  Printf.sprintf "/api/v1/models/metrics/stream?window=%d&bucket_min=%d"
    models_chart_window_minutes models_chart_bucket_minutes

let compute_cache_hit_pct ~input_tokens ~cache_read_tokens =
  if input_tokens <= 0 || cache_read_tokens < 0 || cache_read_tokens > input_tokens
  then None
  else Some (Float.of_int cache_read_tokens /. Float.of_int input_tokens *. 100.0)

let validate_outcomes ~entry_count ~success_count ~error_count ~unobserved_outcome_count =
  if entry_count < 0 || success_count < 0 || error_count < 0
     || unobserved_outcome_count < 0 || success_count > entry_count
     || error_count > entry_count - success_count
     || unobserved_outcome_count > entry_count - success_count - error_count
  then Error "model outcome counts must fit within the entries"
  else Ok ()

let optional_nonnegative_int_opt json key =
  match optional_int_field json key with
  | Error _ as err -> err
  | Ok None -> Ok None
  | Ok (Some n) when n >= 0 -> Ok (Some n)
  | Ok (Some n) -> Error (Printf.sprintf "field %S must be >= 0, got %d" key n)

type paired_cached_input = {
  input_tokens : int;
  cache_read_tokens : int;
  sample_count : int;
}

type model_metrics_bucket = {
  ts_start : float;
  entry_count : int;
  success_count : int;
  error_count : int;
  unobserved_outcome_count : int;
  p50_latency_ms : float option;
  p95_latency_ms : float option;
  error_rate : float;
  total_cost_usd : float option;
  cache_hit_ratio : float option;
  cached_input : paired_cached_input option;
  input_tokens : int option;
  output_tokens : int option;
  cache_read_tokens : int option;
}

type model_metrics_row = {
  model_id : string;
  entry_count : int;
  success_count : int;
  error_count : int;
  unobserved_outcome_count : int;
  avg_tok_per_sec : float option;
  p50_latency_ms : float option;
  p95_latency_ms : float option;
  total_input_tokens : int option;
  total_output_tokens : int option;
  total_cache_read_tokens : int option;
  total_cache_creation_tokens : int option;
  cached_input : paired_cached_input option;
  total_cost_usd : float option;
  total_tool_calls : int;
  buckets : model_metrics_bucket list;
}

type aggregated_metrics_bucket = {
  ts_start : float;
  entry_count : int;
  success_count : int;
  error_count : int;
  total_cost_usd : float option;
  p95_latency_ms : float option;
  cache_hit_pct : float option;
  input_tokens : int option;
  output_tokens : int option;
  cache_read_tokens : int option;
}

type models_metrics_snapshot = {
  window_minutes : int;
  bucket_minutes : int;
  total_entries : int;
  total_error_entries : int;
  models : model_metrics_row list;
  hourly_buckets : aggregated_metrics_bucket list;
  fleet_cache_hit_pct : float Observed.t;
  fleet_cost_usd : float Observed.t;
  fleet_input_tokens : int;
  fleet_output_tokens : int;
  fleet_cache_read_tokens : int;
  fleet_cache_creation_tokens : int;
  fleet_tool_calls : int;
  fleet_p95_latency_ms : float option;
}

let paired_cached_input_of ~input_tokens ~cache_read_tokens ~sample_count =
  if
    input_tokens <= 0 || cache_read_tokens < 0
    || cache_read_tokens > input_tokens
    || sample_count <= 0
  then
    Error "cached_input needs positive samples, input, and cache reads within input"
  else Ok { input_tokens; cache_read_tokens; sample_count }

let decode_paired_cached_input json =
  match optional_object_field json "cached_input" with
  | Error _ as err -> err
  | Ok None -> Ok None
  | Ok (Some ci) ->
      let* input_tokens = required_nonnegative_int_field ci "input_tokens" in
      let* cache_read_tokens =
        required_nonnegative_int_field ci "cache_read_tokens"
      in
      let* sample_count = required_nonnegative_int_field ci "sample_count" in
      let* paired =
        paired_cached_input_of ~input_tokens ~cache_read_tokens ~sample_count
      in
      Ok (Some paired)

let decode_model_metrics_bucket json =
  let* ts_start = required_finite_float json "ts_start" in
  let* entry_count = required_nonnegative_int_field json "entry_count" in
  let* success_count = required_nonnegative_int_field json "success_count" in
  let* error_count = required_nonnegative_int_field json "error_count" in
  let* unobserved_outcome_count = required_nonnegative_int_field json "unobserved_outcome_count" in
  let* () = validate_outcomes ~entry_count ~success_count ~error_count ~unobserved_outcome_count in
  let* p50_latency_ms = optional_finite_float json "p50_latency_ms" in
  let* p95_latency_ms = optional_finite_float json "p95_latency_ms" in
  let* error_rate = required_finite_float json "error_rate" in
  let* total_cost_usd = optional_finite_float json "total_cost_usd" in
  let* cache_hit_ratio = optional_finite_float json "cache_hit_ratio" in
  let* cached_input = decode_paired_cached_input json in
  let* input_tokens = optional_nonnegative_int_opt json "input_tokens" in
  let* output_tokens = optional_nonnegative_int_opt json "output_tokens" in
  let* cache_read_tokens = optional_nonnegative_int_opt json "cache_read_tokens" in
  Ok
    {
      ts_start;
      entry_count;
      success_count;
      error_count;
      unobserved_outcome_count;
      p50_latency_ms;
      p95_latency_ms;
      error_rate;
      total_cost_usd;
      cache_hit_ratio;
      cached_input;
      input_tokens;
      output_tokens;
      cache_read_tokens;
    }

let decode_model_metrics_row ~id_field json =
  let* model_id = required_nonblank_string json id_field in
  let* entry_count = required_nonnegative_int_field json "entry_count" in
  let* success_count = required_nonnegative_int_field json "success_count" in
  let* error_count = required_nonnegative_int_field json "error_count" in
  let* unobserved_outcome_count = required_nonnegative_int_field json "unobserved_outcome_count" in
  let* () = validate_outcomes ~entry_count ~success_count ~error_count ~unobserved_outcome_count in
  let* avg_tok_per_sec = optional_finite_float json "avg_tok_per_sec" in
  let* p50_latency_ms = optional_finite_float json "p50_latency_ms" in
  let* p95_latency_ms = optional_finite_float json "p95_latency_ms" in
  let* total_input_tokens =
    optional_nonnegative_int_opt json "total_input_tokens"
  in
  let* total_output_tokens =
    optional_nonnegative_int_opt json "total_output_tokens"
  in
  let* total_cache_read_tokens =
    optional_nonnegative_int_opt json "total_cache_read_tokens"
  in
  let* total_cache_creation_tokens =
    optional_nonnegative_int_opt json "total_cache_creation_tokens"
  in
  let* cached_input = decode_paired_cached_input json in
  let* total_cost_usd = optional_finite_float json "total_cost_usd" in
  let* total_tool_calls = int_field_or json "total_tool_calls" ~default:0 in
  let* bucket_items = optional_list_field json "buckets" in
  let* buckets =
    decode_list "buckets" decode_model_metrics_bucket bucket_items
  in
  Ok
    {
      model_id;
      entry_count;
      success_count;
      error_count;
      unobserved_outcome_count;
      avg_tok_per_sec;
      p50_latency_ms;
      p95_latency_ms;
      total_input_tokens;
      total_output_tokens;
      total_cache_read_tokens;
      total_cache_creation_tokens;
      cached_input;
      total_cost_usd;
      total_tool_calls;
      buckets;
    }

(* A fleet ratio has one denominator. Keep only same-observation pairs,
   including zero reads. Once their sum overflows, no suffix may replace it. *)
type cache_total = Empty | Paired of int * int | Overflow

let add_pair total (pair : paired_cached_input option) =
  match total, pair with
  | Overflow, _ | _, None -> total
  | Empty, Some p -> Paired (p.input_tokens, p.cache_read_tokens)
  | Paired (input, reads), Some p ->
      if p.input_tokens > max_int - input then Overflow
      else Paired (input + p.input_tokens, reads + p.cache_read_tokens)

let paired_percent = function
  | Empty | Overflow -> None
  | Paired (input_tokens, cache_read_tokens) ->
      compute_cache_hit_pct ~input_tokens ~cache_read_tokens

let needs_price ~success_count ~unobserved_outcome_count =
  success_count > 0 || unobserved_outcome_count > 0

type bucket_accum = {
  mutable b_entries : int;
  mutable b_success : int;
  mutable b_errors : int;
  mutable b_cost_sum : float;
  mutable b_cost_reported : int;
  mutable b_cost_unknown : int;
  mutable b_p95 : float option;
  mutable b_pairs : cache_total;
  mutable b_in_tok : int option;
  mutable b_out_tok : int option;
  mutable b_cr_tok : int option;
}

let add_opt_int cur = function
  | None -> cur
  | Some v -> Some (Option.value ~default:0 cur + v)

let aggregate_model_buckets (rows : model_metrics_row list) :
    aggregated_metrics_bucket list =
  let tbl : (int, float * bucket_accum) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (row : model_metrics_row) ->
      List.iter
        (fun (b : model_metrics_bucket) ->
          let key = Int.of_float (Float.round b.ts_start) in
          let _, acc =
            match Hashtbl.find_opt tbl key with
            | Some pair -> pair
            | None ->
                let fresh =
                  {
                    b_entries = 0;
                    b_success = 0;
                    b_errors = 0;
                    b_cost_sum = 0.0;
                    b_cost_reported = 0;
                    b_cost_unknown = 0;
                    b_p95 = None;
                    b_pairs = Empty;
                    b_in_tok = None;
                    b_out_tok = None;
                    b_cr_tok = None;
                  }
                in
                Hashtbl.replace tbl key (b.ts_start, fresh);
                (b.ts_start, fresh)
          in
          acc.b_entries <- acc.b_entries + b.entry_count;
          acc.b_success <- acc.b_success + b.success_count;
          acc.b_errors <- acc.b_errors + b.error_count;
          (* Every reported charge counts, including charges on failures. *)
          (match needs_price ~success_count:b.success_count
                   ~unobserved_outcome_count:b.unobserved_outcome_count, b.total_cost_usd with
          | (true | false), Some c when Float.is_finite c && c >= 0.0 ->
              acc.b_cost_sum <- acc.b_cost_sum +. c;
              acc.b_cost_reported <- acc.b_cost_reported + 1
          | true, (Some _ | None) -> acc.b_cost_unknown <- acc.b_cost_unknown + 1
          | false, (Some _ | None) -> ());
          (match b.p95_latency_ms with
          | Some p when p >= 0.0 -> (
              match acc.b_p95 with
              | None -> acc.b_p95 <- Some p
              | Some prev -> acc.b_p95 <- Some (Float.max prev p))
          | Some _ | None -> ());
          acc.b_pairs <- add_pair acc.b_pairs b.cached_input;
          acc.b_in_tok <- add_opt_int acc.b_in_tok b.input_tokens;
          acc.b_out_tok <- add_opt_int acc.b_out_tok b.output_tokens;
          acc.b_cr_tok <- add_opt_int acc.b_cr_tok b.cache_read_tokens)
        row.buckets)
    rows;
  Hashtbl.fold
    (fun _ (ts_start, acc) out ->
      let cache_hit_pct = paired_percent acc.b_pairs in
      let total_cost_usd =
        if acc.b_cost_reported > 0 && acc.b_cost_unknown = 0 && Float.is_finite acc.b_cost_sum then
          Some acc.b_cost_sum
        else
          None
      in
      {
        ts_start;
        entry_count = acc.b_entries;
        success_count = acc.b_success;
        error_count = acc.b_errors;
        total_cost_usd;
        p95_latency_ms = acc.b_p95;
        cache_hit_pct;
        input_tokens = acc.b_in_tok;
        output_tokens = acc.b_out_tok;
        cache_read_tokens = acc.b_cr_tok;
      }
      :: out)
    tbl []
  |> List.sort (fun (a : aggregated_metrics_bucket) b ->
         Float.compare a.ts_start b.ts_start)

let summarize_metrics_rows ~observed_at (rows : model_metrics_row list) =
  let pairs = ref Empty in
  let tot_in = ref 0 in
  let tot_out = ref 0 in
  let tot_cr = ref 0 in
  let tot_cc = ref 0 in
  let tot_tools = ref 0 in
  let cost_sum = ref 0.0 in
  let cost_seen = ref false in
  let cost_complete = ref true in
  let p95_max = ref None in
  List.iter
    (fun (r : model_metrics_row) ->
      pairs := add_pair !pairs r.cached_input;
      tot_in := !tot_in + Option.value ~default:0 r.total_input_tokens;
      tot_out := !tot_out + Option.value ~default:0 r.total_output_tokens;
      tot_cr := !tot_cr + Option.value ~default:0 r.total_cache_read_tokens;
      tot_cc := !tot_cc + Option.value ~default:0 r.total_cache_creation_tokens;
      tot_tools := !tot_tools + r.total_tool_calls;
      (match needs_price ~success_count:r.success_count
               ~unobserved_outcome_count:r.unobserved_outcome_count, r.total_cost_usd with
      | (true | false), Some c when Float.is_finite c && c >= 0.0 ->
          cost_seen := true;
          cost_sum := !cost_sum +. c
      | true, (Some _ | None) -> cost_complete := false
      | false, (Some _ | None) -> ());
      match r.p95_latency_ms with
      | Some p when Float.is_finite p && p >= 0.0 -> (
          match !p95_max with
          | None -> p95_max := Some p
          | Some prev -> p95_max := Some (Float.max prev p))
      | Some _ | None -> ())
    rows;
  let fleet_cache_hit_pct =
    match paired_percent !pairs with
    | Some pct -> Observed.known ~observed_at pct
    | None -> Observed.unreported
  in
  let fleet_cost_usd =
    if !cost_seen && !cost_complete && Float.is_finite !cost_sum then Observed.known ~observed_at !cost_sum
    else Observed.unreported
  in
  ( fleet_cache_hit_pct
  , fleet_cost_usd
  , !tot_in
  , !tot_out
  , !tot_cr
  , !tot_cc
  , !tot_tools
  , !p95_max )

(* The fleet summary the chart draws from the model rows. The REST body (the
   stream's frames) and the GraphQL answer both end here. *)
let models_metrics_snapshot_of ~observed_at ~window_minutes ~bucket_minutes
    ~total_entries ~total_error_entries models : models_metrics_snapshot =
  let hourly_buckets = aggregate_model_buckets models in
  let ( fleet_cache_hit_pct
      , fleet_cost_usd
      , fleet_input_tokens
      , fleet_output_tokens
      , fleet_cache_read_tokens
      , fleet_cache_creation_tokens
      , fleet_tool_calls
      , fleet_p95_latency_ms ) =
    summarize_metrics_rows ~observed_at models
  in
  {
    window_minutes;
    bucket_minutes;
    total_entries;
    total_error_entries;
    models;
    hourly_buckets;
    fleet_cache_hit_pct;
    fleet_cost_usd;
    fleet_input_tokens;
    fleet_output_tokens;
    fleet_cache_read_tokens;
    fleet_cache_creation_tokens;
    fleet_tool_calls;
    fleet_p95_latency_ms;
  }

let decode_models_metrics ~observed_at json =
  let* _, body = unwrap_v2_or_raw json in
  let* window_minutes = required_nonnegative_int_field body "window_minutes" in
  let* bucket_minutes = int_field_or body "bucket_minutes" ~default:0 in
  let* total_entries = int_field_or body "total_entries" ~default:0 in
  let* total_error_entries = int_field_or body "total_error_entries" ~default:0 in
  let* model_items = required_list_field body "models" in
  let* models =
    decode_list "models" (decode_model_metrics_row ~id_field:"model_id")
      model_items
  in
  Ok
    (models_metrics_snapshot_of ~observed_at ~window_minutes ~bucket_minutes
       ~total_entries ~total_error_entries models)

(* atdgen accepts quoted numbers, so a count of ["3"] or a latency of ["NaN"]
   would read as data. Check the JSON scalars before coercion, with the field
   readers the REST body goes through. The generated reader still owns field
   presence, nesting and the record. *)
let validate_models_metrics_cached_input json =
  let* cached = optional_object_field json "cachedInput" in
  match cached with
  | None -> Ok ()
  | Some ci ->
      let* _ = required_nonnegative_int_field ci "inputTokens" in
      let* _ = required_nonnegative_int_field ci "cacheReadTokens" in
      let* _ = required_nonnegative_int_field ci "sampleCount" in
      Ok ()

let validate_models_metrics_bucket bucket =
  let* _ = required_finite_float bucket "tsStart" in
  let* entry_count = required_nonnegative_int_field bucket "entryCount" in
  let* success_count = required_nonnegative_int_field bucket "successCount" in
  let* error_count = required_nonnegative_int_field bucket "errorCount" in
  let* unobserved_outcome_count = required_nonnegative_int_field bucket "unobservedOutcomeCount" in
  let* () = validate_outcomes ~entry_count ~success_count ~error_count ~unobserved_outcome_count in
  let* _ = optional_finite_float bucket "p50LatencyMs" in
  let* _ = optional_finite_float bucket "p95LatencyMs" in
  let* _ = required_finite_float bucket "errorRate" in
  let* _ = optional_finite_float bucket "totalCostUsd" in
  let* _ = optional_finite_float bucket "cacheHitRatio" in
  let* () = validate_models_metrics_cached_input bucket in
  let* _ = optional_nonnegative_int_opt bucket "inputTokens" in
  let* _ = optional_nonnegative_int_opt bucket "outputTokens" in
  let* _ = optional_nonnegative_int_opt bucket "cacheReadTokens" in
  Ok ()

let validate_models_metrics_model model =
  let* _ = required_nonblank_string model "modelId" in
  let* entry_count = required_nonnegative_int_field model "entryCount" in
  let* success_count = required_nonnegative_int_field model "successCount" in
  let* error_count = required_nonnegative_int_field model "errorCount" in
  let* unobserved_outcome_count = required_nonnegative_int_field model "unobservedOutcomeCount" in
  let* () = validate_outcomes ~entry_count ~success_count ~error_count ~unobserved_outcome_count in
  let* _ = optional_finite_float model "avgTokPerSec" in
  let* _ = optional_finite_float model "p50LatencyMs" in
  let* _ = optional_finite_float model "p95LatencyMs" in
  let* _ = optional_nonnegative_int_opt model "totalInputTokens" in
  let* _ = optional_nonnegative_int_opt model "totalOutputTokens" in
  let* _ = optional_nonnegative_int_opt model "totalCacheReadTokens" in
  let* _ = optional_nonnegative_int_opt model "totalCacheCreationTokens" in
  let* () = validate_models_metrics_cached_input model in
  let* _ = optional_finite_float model "totalCostUsd" in
  let* _ = required_int_field model "totalToolCalls" in
  let* buckets = required_list_field model "buckets" in
  let* _ = decode_list "buckets" validate_models_metrics_bucket buckets in
  Ok ()

let validate_models_metrics_scalars data =
  let* metrics = required_object_field data "modelsMetrics" in
  let* _ = required_nonnegative_int_field metrics "windowMinutes" in
  let* _ = required_nonnegative_int_field metrics "bucketMinutes" in
  let* _ = required_nonnegative_int_field metrics "totalEntries" in
  let* _ = required_nonnegative_int_field metrics "totalErrorEntries" in
  let* models = required_list_field metrics "models" in
  let* _ = decode_list "models" validate_models_metrics_model models in
  Ok ()

let models_metrics_cached_input_of_graphql = function
  | None -> Ok None
  | Some (c : Models_metrics_graphql_t.cached_input) ->
      let* paired =
        paired_cached_input_of ~input_tokens:c.input_tokens
          ~cache_read_tokens:c.cache_read_tokens ~sample_count:c.sample_count
      in
      Ok (Some paired)

let models_metrics_bucket_of_graphql
    (b : Models_metrics_graphql_t.models_metrics_bucket) :
    (model_metrics_bucket, string) result =
  let* cached_input = models_metrics_cached_input_of_graphql b.cached_input in
  Ok
    {
      ts_start = b.ts_start;
      entry_count = b.entry_count;
      success_count = b.success_count;
      error_count = b.error_count;
      unobserved_outcome_count = b.unobserved_outcome_count;
      p50_latency_ms = b.p50_latency_ms;
      p95_latency_ms = b.p95_latency_ms;
      error_rate = b.error_rate;
      total_cost_usd = b.total_cost_usd;
      cache_hit_ratio = b.cache_hit_ratio;
      cached_input;
      input_tokens = b.input_tokens;
      output_tokens = b.output_tokens;
      cache_read_tokens = b.cache_read_tokens;
    }

let models_metrics_model_of_graphql
    (m : Models_metrics_graphql_t.models_metrics_model) :
    (model_metrics_row, string) result =
  let* cached_input = models_metrics_cached_input_of_graphql m.cached_input in
  let* buckets =
    decode_list "buckets" models_metrics_bucket_of_graphql m.buckets
  in
  Ok
    {
      model_id = String.trim m.model_id;
      entry_count = m.entry_count;
      success_count = m.success_count;
      error_count = m.error_count;
      unobserved_outcome_count = m.unobserved_outcome_count;
      avg_tok_per_sec = m.avg_tok_per_sec;
      p50_latency_ms = m.p50_latency_ms;
      p95_latency_ms = m.p95_latency_ms;
      total_input_tokens = m.total_input_tokens;
      total_output_tokens = m.total_output_tokens;
      total_cache_read_tokens = m.total_cache_read_tokens;
      total_cache_creation_tokens = m.total_cache_creation_tokens;
      cached_input;
      total_cost_usd = m.total_cost_usd;
      total_tool_calls = m.total_tool_calls;
      buckets;
    }

(* The answer of [Query.modelsMetrics]; the model rows and the fleet summary are
   the ones the REST body decodes to. *)
let decode_models_metrics_query ~observed_at json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* () = validate_models_metrics_scalars data in
  let* (root : Models_metrics_graphql_t.query_root) =
    try
      Ok
        (Models_metrics_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("models metrics GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("models metrics GraphQL JSON error: " ^ msg)
  in
  let metrics = root.Models_metrics_graphql_t.models_metrics in
  let* models =
    decode_list "models" models_metrics_model_of_graphql metrics.models
  in
  Ok
    (models_metrics_snapshot_of ~observed_at
       ~window_minutes:metrics.window_minutes
       ~bucket_minutes:metrics.bucket_minutes
       ~total_entries:metrics.total_entries
       ~total_error_entries:metrics.total_error_entries models)
