open Masc_tui_core
open Masc_tui_protocol

type velocity_series_kind =
  | Velocity_tokens of (float * float * float) list
  | Velocity_calls_and_spend of (float * float * float option) list
  | Velocity_tool_calls_and_p95 of Wire_tool_series.bucket list
  | Velocity_empty

type keeper_spend_row = {
  keeper : string;
  company : string;
  calls : int option;
  turns : int option;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_hit_pct : float Observed.t;
  cost_usd : float option;
}

type company_spend_group = {
  company : string;
  total_cost_usd : float option;
  calls : int option;
  turns : int option;
  members : keeper_spend_row list;
}

let best_cache_hit_pct_of ~models_metrics ~runtime_metrics =
  let first_val xs =
    List.find_opt Observed.is_value xs
    |> Option.value ~default:Observed.unreported
  in
  let rt_pct =
    match Observed.to_option runtime_metrics with
    | Some (r : Wire_runtime_metrics.runtime_metrics_snapshot) -> r.fleet_cache_hit_pct
    | None -> Observed.unreported
  in
  let mdl_pct =
    match Observed.to_option models_metrics with
    | Some (m : Wire_model_metrics.models_metrics_snapshot) -> m.fleet_cache_hit_pct
    | None -> Observed.unreported
  in
  first_val [ rt_pct; mdl_pct ]

let apply_keeper_costs ~observed_at keeper_costs t =
  {
    t with
    Runtime_state.keeper_costs =
      Observed.settle (Observed.answer ~observed_at keeper_costs) t.Runtime_state.keeper_costs;
  }

let apply_efficiency ~observed_at efficiency t =
  {
    t with
    Runtime_state.efficiency =
      Observed.settle (Observed.answer ~observed_at efficiency) t.Runtime_state.efficiency;
  }

let apply_models_metrics ~observed_at models_metrics t =
  {
    t with
    Runtime_state.models_metrics =
      Observed.settle (Observed.answer ~observed_at models_metrics) t.Runtime_state.models_metrics;
  }

let apply_runtime_metrics ~observed_at runtime_metrics t =
  {
    t with
    Runtime_state.runtime_metrics =
      Observed.settle (Observed.answer ~observed_at runtime_metrics) t.Runtime_state.runtime_metrics;
  }

let apply_runtime_resolved ~observed_at (snap : Wire_runtime_resolved.runtime_resolved_snapshot) t =
  {
    t with
    Runtime_state.runtime_resolved =
      Observed.settle (Observed.answer ~observed_at snap) t.Runtime_state.runtime_resolved;
  }
let map_models f t = { t with Runtime_state.models = f t.Runtime_state.models }

let effective_cache_hit_pct t =
  best_cache_hit_pct_of ~models_metrics:t.Runtime_state.models_metrics
    ~runtime_metrics:t.Runtime_state.runtime_metrics

type spend_24h_source =
  | Spend_provider_24h
  | Spend_keeper_turns_24h
  | Spend_unreported

type spend_24h_breakdown = {
  source : spend_24h_source;
  total_usd : float Observed.t;
  provider_usd : float Observed.t;
  keeper_attributed_usd : float Observed.t;
  system_unattributed_usd : float option;
}

type spend_table_window =
  | Spend_window_mtd of { month : string; days_covered : int }
  | Spend_window_month_complete of { month : string; days_covered : int }
  | Spend_window_24h of { window_minutes : int }
  | Spend_window_none

let provider_spend_24h_usd t =
  match Observed.to_option t.Runtime_state.models_metrics with
  | Some m when Observed.is_value m.fleet_cost_usd -> m.fleet_cost_usd
  | Some _ | None -> (
      match Observed.to_option t.Runtime_state.runtime_metrics with
      | Some r when Observed.is_value r.fleet_cost_usd -> r.fleet_cost_usd
      | Some _ | None -> Observed.unreported)

let window_cost (row : Wire_keeper_costs.keeper_cost_row) =
  if row.rows_unread || row.cost_missing_samples <> 0
     || row.cost_reported_samples <> row.sample_count
  then None
  else match Observed.to_option row.total_cost_usd with
  | Some c when Float.is_finite c && c >= 0. -> Some c
  | Some _ | None -> None

let keeper_attributed_spend_24h_usd t =
  match t.Runtime_state.keeper_costs with
  | Observed.Value { data; observed_at; _ } when data.window_minutes = 24 * 60 ->
      let rec sum acc seen = function
        | [] ->
          if seen && Float.is_finite acc then Observed.known ~observed_at acc
          else Observed.unreported
        | row :: rest ->
          match window_cost row with
          | Some c -> sum (acc +. c) true rest
          | None when not row.rows_unread && row.sample_count = 0
                      && row.cost_reported_samples = 0 && row.cost_missing_samples = 0 ->
            sum acc seen rest
          | None -> Observed.unreported
      in
      sum 0. false data.rows
  | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
  | Observed.Failed _ ->
      Observed.unreported

let effective_spend_24h_usd t =
  let prov = provider_spend_24h_usd t in
  if Observed.is_value prov then prov else keeper_attributed_spend_24h_usd t

let spend_24h_breakdown t =
  let provider_usd = provider_spend_24h_usd t in
  let keeper_attributed_usd = keeper_attributed_spend_24h_usd t in
  let source, total_usd =
    if Observed.is_value provider_usd then (Spend_provider_24h, provider_usd)
    else if Observed.is_value keeper_attributed_usd then
      (Spend_keeper_turns_24h, keeper_attributed_usd)
    else (Spend_unreported, Observed.unreported)
  in
  (* A Keeper's unread records are missing from its sum, so the difference would
     be that Keeper's spend and not the system's. *)
  let every_record_read =
    match Observed.to_option t.Runtime_state.keeper_costs with
    | Some costs ->
        List.for_all
          (fun (row : Wire_keeper_costs.keeper_cost_row) -> not row.rows_unread)
          costs.rows
    | None -> false
  in
  let system_unattributed_usd =
    match
      (Observed.to_option provider_usd, Observed.to_option keeper_attributed_usd)
    with
    | Some p, Some k
      when every_record_read && Float.is_finite p && Float.is_finite k
           && p > k +. 0.005 ->
        Some (p -. k)
    | _ -> None
  in
  {
    source;
    total_usd;
    provider_usd;
    keeper_attributed_usd;
    system_unattributed_usd;
  }

let keeper_spend_table_window t =
  match Observed.to_option t.Runtime_state.efficiency with
  | Some eff -> (
      match eff.window_kind with
      | Some Wire_keeper_efficiency.Efficiency_month_complete ->
          Spend_window_month_complete
            { month = eff.month; days_covered = eff.days_covered }
      | Some Wire_keeper_efficiency.Efficiency_month_mtd | None ->
          Spend_window_mtd
            { month = eff.month; days_covered = eff.days_covered })
  | None -> (
      match Observed.to_option t.Runtime_state.keeper_costs with
      | Some kc when kc.rows <> [] ->
          Spend_window_24h { window_minutes = kc.window_minutes }
      | Some _ | None -> Spend_window_none)

type monthly_tool_coverage = {
  recorded_calls : int;
  measured_durations : int;
  missing_durations : int;
  invalid_durations : int;
  duration_overflow : bool;
}

let monthly_tool_coverage (month : Wire_keeper_efficiency.efficiency_month) =
  List.fold_left
    (fun acc (row : Wire_keeper_efficiency.keeper_efficiency_row) ->
      let t = row.tool_timing in
      { recorded_calls = acc.recorded_calls + row.calls
      ; measured_durations = acc.measured_durations + t.measured
      ; missing_durations = acc.missing_durations + t.missing
      ; invalid_durations = acc.invalid_durations + t.invalid
      ; duration_overflow = acc.duration_overflow || t.overflowed
      })
    { recorded_calls = 0; measured_durations = 0; missing_durations = 0
    ; invalid_durations = 0; duration_overflow = false }
    month.keepers

let monthly_duration_notice t =
  Option.bind (Observed.to_option t.Runtime_state.efficiency) (fun month ->
    let c = monthly_tool_coverage month in
    if c.duration_overflow || c.missing_durations > 0 || c.invalid_durations > 0
    then Some c else None)

let tool_series_totals t =
  match Observed.to_option (Runtime_tools_store.daily_tool_usage t) with
  | None -> None
  | Some s -> Some (s.total_calls, s.total_failures, s.p95_ms)

let cache_hit_series_24h t =
  let from_buckets (buckets : Wire_model_metrics.aggregated_metrics_bucket list) =
    List.map
      (fun (b : Wire_model_metrics.aggregated_metrics_bucket) ->
        (b.ts_start, b.cache_hit_pct))
      buckets
  in
  match Observed.to_option t.Runtime_state.models_metrics with
  | Some m when m.hourly_buckets <> [] -> from_buckets m.hourly_buckets
  | Some _ | None -> (
      match Observed.to_option t.Runtime_state.runtime_metrics with
      | Some r when r.hourly_buckets <> [] -> from_buckets r.hourly_buckets
      | Some _ | None -> [])

let velocity_series_24h t =
  let token_pts_of_eff (eff : Wire_keeper_efficiency.efficiency_month) =
    List.filter_map
      (fun (s : Wire_keeper_efficiency.token_velocity_sample) ->
        match
          ( Observed.to_option s.input_tok_per_min
          , Observed.to_option s.output_tok_per_min )
        with
        | Some inp, Some outp ->
            let cr = Option.value ~default:0.0 (Observed.to_option s.cache_read_tok_per_min) in
            Some (s.at_unix, Float.max inp cr, outp)
        | _ -> None)
      eff.velocity
  in
  let from_eff =
    match Observed.to_option t.Runtime_state.efficiency with
    | Some eff -> token_pts_of_eff eff
    | None -> []
  in
  if from_eff <> [] then Velocity_tokens from_eff
  else
    let buckets =
      match Observed.to_option t.Runtime_state.models_metrics with
      | Some m when m.hourly_buckets <> [] -> m.hourly_buckets
      | Some _ | None -> (
          match Observed.to_option t.Runtime_state.runtime_metrics with
          | Some r -> r.hourly_buckets
          | None -> [])
    in
    let token_pts_of_buckets =
      List.filter_map
        (fun (b : Wire_model_metrics.aggregated_metrics_bucket) ->
          match (b.input_tokens, b.output_tokens) with
          | Some inp, Some outp ->
              Some (b.ts_start, Float.of_int inp, Float.of_int outp)
          | _ -> None)
        buckets
    in
    if token_pts_of_buckets <> [] then Velocity_tokens token_pts_of_buckets
    else if buckets <> [] then
      Velocity_calls_and_spend
        (List.map
           (fun (b : Wire_model_metrics.aggregated_metrics_bucket) ->
             (b.ts_start, Float.of_int b.entry_count, b.total_cost_usd))
           buckets)
    else
      match Observed.to_option (Runtime_tools_store.daily_tool_usage t) with
      | Some { series = ts; _ } when ts.buckets <> [] ->
          Velocity_tool_calls_and_p95 ts.buckets
      | Some _ | None -> Velocity_empty

let sync_keeper_companies (ks : Wire_keepers_roster.keeper_summary list) t =
  let keeper_companies =
    List.fold_left
      (fun acc (g : Keeper_companies.company_group) ->
        List.fold_left
          (fun acc (k : Wire_keepers_roster.keeper_summary) ->
            Runtime_state.String_map.add k.name g.company acc)
          acc g.keepers)
      Runtime_state.String_map.empty
      (Keeper_companies.group_by_company ks)
  in
  { t with Runtime_state.keeper_companies }

let keeper_costs_24h_assoc t =
  match Observed.to_option t.Runtime_state.keeper_costs with
  | None -> []
  | Some kc ->
      List.filter_map
        (fun (r : Wire_keeper_costs.keeper_cost_row) ->
          match Observed.to_option r.total_cost_usd with
          | Some c -> Some (r.keeper_name, c)
          | None -> None)
        kc.rows

(* The roster carries no cost or tokens; keeper-costs is their one source.
   A keeper the response lists no row for reads as [Absent]. *)
let keeper_cost_field ~keeper t field =
  let value =
    Observed.bind t.Runtime_state.keeper_costs (fun (kc : Wire_keeper_costs.keeper_costs_window) ->
        match
          List.find_opt
            (fun (r : Wire_keeper_costs.keeper_cost_row) ->
              String.equal r.keeper_name keeper)
            kc.rows
        with
        | Some r -> field r
        | None -> Observed.absent)
  in
  if Observed.is_stale t.Runtime_state.keeper_costs then Observed.invalidate value else value

let keeper_cost_usd ~keeper t =
  keeper_cost_field ~keeper t (fun (r : Wire_keeper_costs.keeper_cost_row) ->
      r.total_cost_usd)

let keeper_tokens ~keeper t =
  keeper_cost_field ~keeper t (fun (r : Wire_keeper_costs.keeper_cost_row) ->
      r.total_tokens)

let keeper_costs_window_label t =
  match Observed.to_option t.Runtime_state.keeper_costs with
  | Some kc -> Some (Printf.sprintf "%dh" (Int.max 1 (kc.window_minutes / 60)))
  | None -> None

let compare_keeper_spend (a : keeper_spend_row) (b : keeper_spend_row) =
  let c = Option.compare Float.compare b.cost_usd a.cost_usd in
  if c <> 0 then c
  else
    let cc = Option.compare Int.compare b.calls a.calls in
    if cc <> 0 then cc else String.compare a.keeper b.keeper

let keeper_spend_rows t : keeper_spend_row list =
  let company_of name =
    Option.value ~default:"Other"
      (Runtime_state.String_map.find_opt name t.Runtime_state.keeper_companies)
  in
  let raw =
    match Observed.to_option t.Runtime_state.efficiency with
    | Some eff ->
        List.map
          (fun (k : Wire_keeper_efficiency.keeper_efficiency_row) : keeper_spend_row ->
            { keeper = k.keeper
            ; company = company_of k.keeper
            ; calls = if k.tool_timing.rows_complete then Some k.calls else None
            ; turns = if eff.cost_rows_rejected = 0 then Some k.turns else None
            ; cache_paired_read_tokens = k.cache_paired_read_tokens
            ; cache_paired_input_tokens = k.cache_paired_input_tokens
            ; cache_hit_pct = k.cache_hit_pct
            ; cost_usd = if k.cost_complete then Some k.cost_usd else None })
          eff.keepers
        |> List.stable_sort compare_keeper_spend
    | None -> (
        match Observed.to_option t.Runtime_state.keeper_costs with
        | None -> []
        | Some kc ->
            List.map
              (fun (r : Wire_keeper_costs.keeper_cost_row) : keeper_spend_row ->
                (* A sample covers a turn with readable latency. It carries
                   neither the tool count nor the split of total tokens. *)
                let cost_usd = window_cost r in
                { keeper = r.keeper_name
                ; company = company_of r.keeper_name
                ; calls = None
                ; turns = if r.rows_unread then None else Some r.sample_count
                ; cache_paired_read_tokens = None
                ; cache_paired_input_tokens = None
                ; cache_hit_pct = Observed.unreported
                ; cost_usd })
              kc.rows
            |> List.stable_sort compare_keeper_spend)
  in
  let q = String.trim t.Runtime_state.filter_query in
  if String.equal q "" then raw
  else
    List.filter
      (fun (r : keeper_spend_row) ->
        Text_util.contains_ci ~needle:q r.keeper || Text_util.contains_ci ~needle:q r.company)
      raw

let cache_hit_pct_of_spend_rows rows =
  let paired_input, paired_read, paired_count =
    List.fold_left
      (fun (input_total, read_total, count) (row : keeper_spend_row) ->
        match row.cache_paired_input_tokens, row.cache_paired_read_tokens with
        | Some input, Some read when input > 0 && read >= 0 && read <= input ->
            (input_total + input, read_total + read, count + 1)
        | Some _, Some _ | Some _, None | None, Some _ | None, None ->
            (input_total, read_total, count))
      (0, 0, 0) rows
  in
  if paired_count > 0 then
    Some (100.0 *. Float.of_int paired_read /. Float.of_int paired_input)
  else
    match rows with
    | [ row ] -> Observed.to_option row.cache_hit_pct
    | [] | _ :: _ :: _ -> None

let grouped_keeper_spend_rows t : company_spend_group list =
  let rows = keeper_spend_rows t in
  let comp_tbl : (string, keeper_spend_row list) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (r : keeper_spend_row) ->
      let prev =
        match Hashtbl.find_opt comp_tbl r.company with Some xs -> xs | None -> []
      in
      Hashtbl.replace comp_tbl r.company (r :: prev))
    rows;
  Hashtbl.fold
    (fun company rev_members acc ->
      let members = List.stable_sort compare_keeper_spend (List.rev rev_members) in
      let sum add zero get =
        List.fold_left (fun acc (m : keeper_spend_row) ->
          match acc, get m with
          | Some a, Some b -> add a b
          | None, _ | Some _, None -> None) (Some zero) members
      in
      let plus a b = if b > max_int - a then None else Some (a + b) in
      let amount a b = if Float.is_finite (a +. b) then Some (a +. b) else None in
      let total_cost_usd = sum amount 0. (fun m -> m.cost_usd) in
      let calls = sum plus 0 (fun m -> m.calls) in
      let turns = sum plus 0 (fun m -> m.turns) in
      { company; total_cost_usd; calls; turns; members } :: acc)
    comp_tbl []
  |> List.sort (fun (a : company_spend_group) (b : company_spend_group) ->
         let c = Option.compare Float.compare b.total_cost_usd a.total_cost_usd in
         if c <> 0 then c else String.compare a.company b.company)

let keeper_spend_display_rows t : keeper_spend_row list =
  List.concat_map
    (fun (g : company_spend_group) -> g.members)
    (grouped_keeper_spend_rows t)

let selected_keeper_spend_row t =
  let rows = keeper_spend_display_rows t in
  List.nth_opt rows (Text_util.clamp_index (List.length rows) t.Runtime_state.selected_index)

let cost_per_turn ~cost_usd ~turns =
  match cost_usd, turns with
  | Some cost, Some count when count > 0 && Float.is_finite cost && cost >= 0. ->
    Some (cost /. float_of_int count)
  | (None | Some _), (None | Some _) -> None
