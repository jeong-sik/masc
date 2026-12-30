(** Model_inference_metrics_aggregate — per-model and per-provider
    aggregation for {!Model_inference_metrics}.

    Takes parsed raw entries from {!Model_inference_metrics_reader} and
    produces the derived summaries consumed by the JSON layer and the
    keeper prompt feedback renderer.

    Stage 04 of the godfile decomposition build plan
    (docs/audit/2026-05-18-godfile-decomposition-build-plan.html, Lane A).
    Internal sibling module of the facade; do not call directly from
    outside the library. *)

open Model_inference_metrics_entry
open Model_inference_metrics_reader

(* ── Aggregate by model ─────────────────────────────────── *)

let is_error_entry (e : raw_entry) =
  match e.outcome with
  | Some Keeper_decision_outcome.Failed -> true
  | None | Some Keeper_decision_outcome.(Success | Checkpoint | Input_required | Rested) -> false
;;

(* A rest is neither: the provider asked the turn to stop, so it has no usage
   to sample and is no error. *)
let is_success_entry (e : raw_entry) =
  match e.outcome with
  | Some Keeper_decision_outcome.(Success | Checkpoint | Input_required) -> true
  | None | Some Keeper_decision_outcome.(Failed | Rested) -> false
;;

let cached_input_of_entries (entries : raw_entry list) : cached_input option =
  let rec sum total samples = function
    | [] ->
      Option.map (fun (pair : Prompt_cache_counts.t) ->
        { ci_input_tokens = pair.input; ci_cache_read_tokens = pair.read
        ; ci_sample_count = samples }) total
    | (e : raw_entry) :: rest ->
      let pair =
        match e.usage_reported, e.input_tokens with
        | Some true, Some input
          when input > 0 && measurement_eligible e
               && Usage_counter_evidence.permits_counters e.usage_trust ->
          Prompt_cache_counts.make ~input ~read:e.cache_read_tokens ~write:e.cache_creation_tokens
        | _ -> None
      in
      (match total, pair with
       | _, None -> sum total samples rest
       | None, Some _ -> sum pair (samples + 1) rest
       | Some prev, Some counts ->
         match Prompt_cache_counts.add prev counts with
         | None -> None
         | Some _ as next -> sum next (samples + 1) rest)
  in
  sum None 0 entries
;;

let counted_entry = function
  | Turn entry | Turn_without_ledger_row entry | Reading entry -> entry
;;

let turn_of_counted = function
  | Turn entry | Turn_without_ledger_row entry -> Some entry
  | Reading (_ : raw_entry) -> None
;;

(* The usage a counted entry adds: a turn's own ledger row and a reading's.
   A decision without its turn row adds none; the ledger holds that spend,
   if at all, as readings. *)
let spend_of_counted = function
  | Turn entry | Reading entry -> Some entry
  | Turn_without_ledger_row (_ : raw_entry) -> None
;;

(* What a group spent: each eligible entry whose usage is its own ledger
   row, and every reading. A failed decision carries no usage, so its
   readings are all here and nothing counts twice. *)
let spend_entries_of (counted : counted list) : raw_entry list =
  List.filter_map spend_of_counted counted
  |> List.filter measurement_eligible
;;

let as_turns (entries : raw_entry list) : counted list =
  List.map (fun entry -> Turn entry) entries
;;

let group_counted (counted : counted list) : counted list StringMap.t =
  List.fold_left
    (fun m c ->
       let model = (counted_entry c).model in
       let prev =
         match StringMap.find_opt model m with
         | Some l -> l
         | None -> []
       in
       StringMap.add model (c :: prev) m)
    StringMap.empty
    counted
;;

(* The cost of a set of turns. A failed call can still incur a reported
   charge. Failed calls without reported cost did not contribute to the
   model total before; successes and ledger-only entries require prices.
   Readings do not add cost yet, also where their row reports one, so a
   runtime's cost leaves out the earlier requests of its turns.
   A row and each of its buckets read cost the same way, so the hours of a
   row never say "unknown" where the row says a number. *)
let turn_cost_total (entries : raw_entry list) : float option =
  entries
  |> List.filter (fun e -> Option.is_some e.cost_usd || measurement_eligible e)
  |> complete_sum ( +. ) (fun e -> e.cost_usd)
;;

(* The same rule one level up. The terminal adds up the model rows this way
   too, so its own total and the one the server sends do not disagree. *)
let fleet_cost_usd (models : model_stats list) : float option =
  let known_cost (m : model_stats) =
    match m.total_cost_usd with
    | Some cost when Float.is_finite cost && cost >= 0.0 -> Some cost
    | Some _ | None -> None
  in
  models
  |> List.filter (fun (m : model_stats) ->
    Option.is_some (known_cost m) || m.success_count > 0 || m.unobserved_outcome_count > 0)
  |> complete_sum ( +. ) known_cost
;;

(* The newest first; of two with one time, the earlier in the list. Most entries
   are older than the ones already taken, and those cost no allocation. *)
let newest_entries ~count (entries : raw_entry list) : raw_entry list =
  let at_least_as_new (entry : raw_entry) (kept : raw_entry) =
    Float.compare kept.ts_unix entry.ts_unix >= 0 in
  let rec add entry room newest =
    match newest with
    | _ when room = 0 -> []
    | kept :: rest when at_least_as_new entry kept -> kept :: add entry (room - 1) rest
    | older -> entry :: List.take (room - 1) older
  in
  List.fold_left
    (fun newest entry ->
       if List.compare_length_with newest count = 0
          && List.for_all (at_least_as_new entry) newest
       then newest
       else add entry count newest)
    []
    entries
;;

let aggregate_counted (counted : counted list) : model_stats list =
  let tbl = group_counted counted in
  StringMap.fold
    (fun model_id counted acc ->
       let entries = List.filter_map turn_of_counted counted in
       let n = List.length entries in
       let samples = List.filter measurement_eligible entries in
       let spend_entries = spend_entries_of counted in
       let tok_vals =
         List.filter_map (fun e -> e.tok_per_sec) samples |> Array.of_list
       in
       let prompt_vals =
         List.filter_map (fun e -> e.prompt_tok_per_sec) samples |> Array.of_list
       in
       let hw_vals =
         List.filter_map (fun e -> e.hw_decode_tok_per_sec) samples
         |> Array.of_list
       in
       let peak_vals =
         List.filter_map (fun e -> e.peak_memory_gb) samples |> Array.of_list
       in
       Array.sort Float.compare peak_vals;
       let lat_vals =
         List.filter_map (fun e -> e.latency_ms) samples |> Array.of_list
       in
       let sample_count = List.length samples in
       let success_count = count_if is_success_entry samples in
       let error_count = count_if is_error_entry entries in
       let rested_count = count_if (fun e -> e.outcome = Some Keeper_decision_outcome.Rested) entries in
       let unobserved_outcome_count = count_if (fun e -> Option.is_none e.outcome) entries in
       let total_tool_calls =
         List.fold_left (fun acc e -> acc + e.tool_call_count) 0 entries
       in
       (* Delivery flags and field availability are separate. A legacy
          row without a flag contributes neither a yes nor a no. *)
       let usage_sample_count = count_if (fun e -> e.usage_reported = Some true) samples in
       let telemetry_sample_count = count_if (fun e -> e.telemetry_reported = Some true) samples in
       let usage_missing_count = count_if (fun e -> e.usage_reported = Some false) samples in
       let telemetry_missing_count = count_if (fun e -> e.telemetry_reported = Some false) samples in
       let coverage_reason_counts = coverage_reason_counts_of_entries samples in
       let primary_coverage_reason =
         match coverage_reason_counts with
         | first :: _ -> Some first.crc_reason
         | [] -> None
       in
       let primary_coverage_stage = most_common_stage_of_entries samples in
       let coverage_status =
         if sample_count = 0 && error_count > 0
         then Coverage_error_only
         else if sample_count = 0
         then (* Only rests: no turn reported usage or telemetry. *)
           Coverage_none
         else if usage_sample_count = sample_count && telemetry_sample_count = sample_count
         then Coverage_full
         else if usage_sample_count = 0 && telemetry_sample_count = 0
         then Coverage_none
         else Coverage_partial
       in
       (* thinking_fraction: count of entries with thinking_enabled=true over
       entries that reported the field. Entries without the field (older jsonl
       rows, providers that don't expose it) are excluded from denominator —
       None when no reporter at all. *)
       let thinking_fraction =
         let reported = List.filter_map (fun e -> e.thinking_enabled) samples in
         match reported with
         | [] -> None
         | xs ->
           let total = List.length xs in
           let on_count = count_if (fun x -> x) xs in
           Some (float_of_int on_count /. float_of_int total)
       in
       let p50_tok_per_sec, p95_tok_per_sec = median_and_p95 tok_vals in
       let prompt_p50_tok_per_sec, prompt_p95_tok_per_sec = median_and_p95 prompt_vals in
       let hw_decode_p50_tok_per_sec, hw_decode_p95_tok_per_sec = median_and_p95 hw_vals in
       let p50_latency_ms, p95_latency_ms = median_and_p95 lat_vals in
       let stats =
         { model_id
         ; entry_count = n
         ; avg_tok_per_sec = average_opt tok_vals
         ; p50_tok_per_sec
         ; p95_tok_per_sec
         ; prompt_avg_tok_per_sec = average_opt prompt_vals
         ; prompt_p50_tok_per_sec
         ; prompt_p95_tok_per_sec
         ; hw_decode_avg_tok_per_sec = average_opt hw_vals
         ; hw_decode_p50_tok_per_sec
         ; hw_decode_p95_tok_per_sec
         ; max_peak_memory_gb =
             (if Array.length peak_vals = 0
              then None
              else Some peak_vals.(Array.length peak_vals - 1))
         ; thinking_fraction
         ; avg_latency_ms = average_opt lat_vals
         ; p50_latency_ms
         ; p95_latency_ms
         ; total_input_tokens =
             sum_int_opt (List.filter_map (fun e -> e.input_tokens) spend_entries)
         ; total_output_tokens =
             sum_int_opt (List.filter_map (fun e -> e.output_tokens) spend_entries)
         ; total_cache_read_tokens =
             sum_int_opt (List.filter_map (fun e -> e.cache_read_tokens) spend_entries)
         ; cached_input = cached_input_of_entries spend_entries
         ; total_cache_creation_tokens =
             sum_int_opt (List.filter_map (fun e -> e.cache_creation_tokens) spend_entries)
         ; total_reasoning_tokens =
             sum_int_opt (List.filter_map (fun e -> e.reasoning_tokens) spend_entries)
         ; usage_sample_count
         ; telemetry_sample_count
         ; usage_missing_count
         ; telemetry_missing_count
         ; coverage_status
         ; primary_coverage_stage
         ; primary_coverage_reason
         ; coverage_reason_counts
         ; success_count
         ; error_count
         ; rested_count
         ; unobserved_outcome_count
         ; total_cost_usd = turn_cost_total entries
         ; total_tool_calls
         ; avg_tool_calls_per_turn =
             (if n = 0 then 0.0 else Float.of_int total_tool_calls /. Float.of_int n)
         ; top_tools =
             (let uses : (string, int ref) Hashtbl.t = Hashtbl.create 64 in
              List.iter
                (fun e ->
                   List.iter
                     (fun tool ->
                        match Hashtbl.find_opt uses tool with
                        | Some count -> incr count
                        | None -> Hashtbl.add uses tool (ref 1))
                     e.tools_used)
                entries;
              Hashtbl.fold (fun tool count acc -> (tool, !count) :: acc) uses []
              |> List.sort (fun (tool_a, a) (tool_b, b) ->
                   let cmp = Int.compare b a in
                   if cmp <> 0 then cmp else String.compare tool_a tool_b)
              |> List.take 10)
         ; recent_entries =
             newest_entries ~count:5 samples
             |> List.map (fun e ->
               { re_ts_unix = e.ts_unix
               ; re_outcome = Option.map Keeper_decision_outcome.to_string e.outcome
               ; re_stop_reason = e.stop_reason
               ; re_turn_lane = e.turn_lane
               ; re_input_tokens = e.input_tokens
               ; re_output_tokens = e.output_tokens
               ; re_cache_read_tokens = e.cache_read_tokens
               ; re_cache_creation_tokens = e.cache_creation_tokens
               ; re_latency_ms = e.latency_ms
               ; re_prompt_tok_per_sec = e.prompt_tok_per_sec
               ; re_peak_memory_gb = e.peak_memory_gb
               ; re_cost_usd = e.cost_usd
               ; re_tools_count = e.tool_call_count
               ; re_usage_reported = e.usage_reported
               ; re_telemetry_reported = e.telemetry_reported
               ; re_usage_trust = Usage_counter_evidence.label e.usage_trust
               ; re_usage_anomaly_reasons = Usage_counter_evidence.reasons e.usage_trust
               ; re_coverage_reason = coverage_reason_of_entry e
               ; re_coverage_stage = coverage_stage_of_entry e
               ; re_streaming_ttfrc_ms = e.streaming_ttfrc_ms
               ; re_streaming_inter_chunk_count = e.streaming_inter_chunk_count
               ; re_streaming_inter_chunk_avg_ms = e.streaming_inter_chunk_avg_ms
               })
         ; buckets = []
         }
       in
       stats :: acc)
    tbl
    []
  |> List.sort (fun a b ->
       let cmp = Int.compare b.entry_count a.entry_count in
       if cmp <> 0 then cmp else String.compare a.model_id b.model_id)
;;

let aggregate_by_model (entries : raw_entry list) : model_stats list =
  aggregate_counted (as_turns entries)
;;

let runtime_counted (entries : raw_entry list) : counted list =
  List.filter_map
    (fun (entry : raw_entry) ->
       match entry.inference_key, entry.executed_runtime_id, entry.ledger_row with
       | Some (Cost_ledger.Attempt_inference { attempt; turn = _ }), _,
         (Own_ledger_row | No_ledger_row) ->
         Some (Reading { entry with model = attempt.runtime_id })
       | (Some (Cost_ledger.Turn_inference _) | None), Some runtime_id, Own_ledger_row ->
         Some (Turn { entry with model = runtime_id })
       | (Some (Cost_ledger.Turn_inference _) | None), Some runtime_id, No_ledger_row ->
         Some (Turn_without_ledger_row { entry with model = runtime_id })
       | (Some (Cost_ledger.Turn_inference _) | None), None,
         (Own_ledger_row | No_ledger_row) -> None)
    entries
;;

(* ── Time-bucketed aggregation ──────────────────────────── *)

(** Bucket one row's entries. Returns oldest-first list of non-empty
    buckets: a bucket exists when a turn or a reading falls in it. A
    bucket's turns, outcomes, latency and cost read its turns; its usage
    and cache read what the row's totals read. *)
let bucket_counted (counted : counted list) ~(bucket_sec : int) : bucket_metric list =
  let bsec = if bucket_sec <= 0 then 60 else bucket_sec in
  let bsec_f = Float.of_int bsec in
  let tbl : counted list IntMap.t =
    List.fold_left
      (fun m c ->
         let key = int_of_float (Float.floor ((counted_entry c).ts_unix /. bsec_f)) in
         let prev =
           match IntMap.find_opt key m with
           | Some l -> l
           | None -> []
         in
         IntMap.add key (c :: prev) m)
      IntMap.empty
      counted
  in
  IntMap.fold
    (fun key bucket_counted acc ->
       let bucket_entries = List.filter_map turn_of_counted bucket_counted in
       let spend_entries = spend_entries_of bucket_counted in
       let n = List.length bucket_entries in
       let lat_vals =
         List.filter_map (fun e -> e.latency_ms) bucket_entries |> Array.of_list
       in
       let success_count = count_if (fun e -> is_success_entry e) bucket_entries in
       let error_count = count_if is_error_entry bucket_entries in
       let cached_input = cached_input_of_entries spend_entries in
       let cache_hit_ratio =
         Option.bind cached_input (fun paired ->
           let counts = Prompt_cache_counts.make ~input:paired.ci_input_tokens
               ~read:(Some paired.ci_cache_read_tokens) ~write:None in
           Option.bind counts Prompt_cache_counts.ratio)
       in
       let unobserved_outcome_count =
         count_if (fun e -> Option.is_none e.outcome) bucket_entries
       in
       let error_rate =
         let decided = n - unobserved_outcome_count in
         if decided = 0 then 0.0 else Float.of_int error_count /. Float.of_int decided
       in
       let b_p50_latency_ms, b_p95_latency_ms = median_and_p95 lat_vals in
       let bucket =
         { b_ts_start = Float.of_int key *. bsec_f
         ; b_entry_count = n
         ; b_success_count = success_count
         ; b_error_count = error_count
         ; b_unobserved_outcome_count = unobserved_outcome_count
         ; b_p50_latency_ms
         ; b_p95_latency_ms
         ; b_error_rate = error_rate
         ; b_total_cost_usd = turn_cost_total bucket_entries
         ; b_cache_hit_ratio = cache_hit_ratio
         ; b_cached_input = cached_input
         ; b_input_tokens =
             sum_int_opt (List.filter_map (fun e -> e.input_tokens) spend_entries)
         ; b_output_tokens =
             sum_int_opt (List.filter_map (fun e -> e.output_tokens) spend_entries)
         ; b_cache_read_tokens =
             sum_int_opt (List.filter_map (fun e -> e.cache_read_tokens) spend_entries)
         }
       in
       bucket :: acc)
    tbl
    []
  |> List.sort (fun a b -> Float.compare a.b_ts_start b.b_ts_start)
;;

let aggregate_counted_with_buckets ~bucket_minutes (counted : counted list)
  : model_stats list
  =
  let stats = aggregate_counted counted in
  if bucket_minutes <= 0
  then stats
  else (
    let by_model = group_counted counted in
    List.map
      (fun (s : model_stats) ->
         let rows = Option.value ~default:[] (StringMap.find_opt s.model_id by_model) in
         { s with buckets = bucket_counted rows ~bucket_sec:(bucket_minutes * 60) })
      stats)
;;

let group_entries_by_model (entries : raw_entry list) : (string * raw_entry list) list =
  let tbl : raw_entry list StringMap.t =
    List.fold_left
      (fun m e ->
         let prev =
           match StringMap.find_opt e.model m with
           | Some l -> l
           | None -> []
         in
         StringMap.add e.model (e :: prev) m)
      StringMap.empty
      entries
  in
  StringMap.fold (fun model es acc -> (model, es) :: acc) tbl []
;;

let latency_histogram (entries : raw_entry list) : latency_bucket list =
  let boundaries = [ 1000; 4000; 16000 ] in
  let n = List.length boundaries in
  let bins = Array.make (n + 1) 0 in
  List.iter
    (fun e ->
       match e.latency_ms with
       | None -> ()
       | Some ms ->
         let ms = int_of_float ms in
         let idx =
           match List.find_index (fun b -> ms < b) boundaries with
           | Some i -> i
           | None -> n
         in
         bins.(idx) <- bins.(idx) + 1)
    entries;
  let rec build i lo = function
    | [] -> [ { lo_ms = lo; hi_ms = None; count = bins.(i) } ]
    | hi :: rest ->
      { lo_ms = lo; hi_ms = Some hi; count = bins.(i) } :: build (i + 1) hi rest
  in
  build 0 0 boundaries
;;

(* ── Public compute functions ───────────────────────────── *)

open Result.Syntax

let aggregate_entries ~window_minutes ~bucket_minutes ~cost_read entries =
  let total_error_entries = count_if is_error_entry entries in
  Ok { window_minutes
  ; bucket_minutes
  ; models = aggregate_counted_with_buckets ~bucket_minutes (as_turns entries)
  ; total_entries = List.length entries
  ; total_error_entries
  ; latency_buckets = latency_histogram entries
  ; cost_read
  }
;;

let compute ~base_path ~window_minutes =
  let since_unix = Time_compat.now () -. (Float.of_int window_minutes *. 60.0) in
  let* entries, cost_read = read_complete_entries ~base_path ~since_unix in
  aggregate_entries ~window_minutes ~bucket_minutes:0 ~cost_read entries
;;

let compute_with_buckets ~base_path ~window_minutes ~bucket_minutes =
  let since_unix = Time_compat.now () -. (Float.of_int window_minutes *. 60.0) in
  let* entries, cost_read = read_complete_entries ~base_path ~since_unix in
  aggregate_entries ~window_minutes ~bucket_minutes:(max 1 bucket_minutes) ~cost_read entries
;;

let aggregate_reading ~window_minutes ~bucket_minutes (reading : Model_inference_metrics_kept.reading) =
  match reading.decision_read with
  | Error error -> Error (Decisions_unavailable error)
  | Ok () -> aggregate_entries ~window_minutes ~bucket_minutes
      ~cost_read:reading.cost_read reading.entries
;;

let aggregate_buckets ~base_path ~window_min ~bucket_min =
  let since_unix = Time_compat.now () -. (Float.of_int window_min *. 60.0) in
  let* entries, cost_read = read_complete_entries ~base_path ~since_unix in
  let bucket_sec = if bucket_min <= 0 then 60 else bucket_min * 60 in
  let by_model = group_entries_by_model entries in
  Result.map
    (fun diagnostics ->
       ( List.map
           (fun (model_id, es) ->
              { mb_model_id = model_id
              ; mb_buckets = bucket_counted (as_turns es) ~bucket_sec
              })
           by_model
         |> List.sort (fun a b -> String.compare a.mb_model_id b.mb_model_id)
       , diagnostics ))
    (Result.map_error (fun error -> Costs_unavailable error) cost_read)
;;

(* ── Runtime-lane rollup ────────────────────────────────────
   Public dashboard projections keep aggregate throughput/latency evidence
   while model/provider identity is represented by neutral runtime lanes.

   All means are [entry_count]-weighted. Latency percentiles are
   approximations — averaging per-model p50/p95 does not produce a
   true cross-model percentile, but the closed form here is good enough
   for dashboard sparklines and avoids dragging the raw entry list
   through another aggregation layer. Call sites that need exact
   percentiles should compute them from [recent_entries]. *)
