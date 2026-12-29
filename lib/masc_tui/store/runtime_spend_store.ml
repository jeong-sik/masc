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
  cost_linked_to_turns : bool;
  partial_cost : bool;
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
  cost_linked_to_turns : bool;
  partial_cost : bool;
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
  | Spend_models_24h
  | Spend_runtimes_24h
  | Spend_keeper_turns_24h
  | Spend_unreported

type spend_24h_breakdown = {
  source : spend_24h_source;
  total_usd : float Observed.t;
  keeper_attributed_usd : float Observed.t;
}

type spend_table_window =
  | Spend_window_mtd of { month : string; days_covered : int }
  | Spend_window_month_complete of { month : string; days_covered : int }
  | Spend_window_rolling of { window_minutes : int }
  | Spend_window_none

let day_minutes = Wire_model_metrics.models_chart_window_minutes

let daily_turn_costs t =
  let available ~window_minutes cost =
    window_minutes = day_minutes &&
    Option.exists (fun c -> Float.is_finite c && c >= 0.) (Observed.to_option cost)
  in
  let measured source window amount =
    let amount = if Observed.is_stale window then Observed.invalidate amount else amount in
    Some (source, amount)
  in
  match Observed.to_option t.Runtime_state.models_metrics with
  | Some m when available ~window_minutes:m.window_minutes m.fleet_cost_usd ->
      measured Spend_models_24h t.models_metrics m.fleet_cost_usd
  | Some _ | None ->
      match Observed.to_option t.runtime_metrics with
      | Some r when r.state = Wire_runtime_metrics.Runtime_metrics_ready
                    && r.unattributed_entries = 0
                    && available ~window_minutes:r.window_minutes r.fleet_cost_usd ->
          measured Spend_runtimes_24h t.runtime_metrics r.fleet_cost_usd
      | Some _ | None -> None

let window_charge (row : Wire_keeper_costs.keeper_cost_row) =
  let open Keeper_companies in
  if row.rows_unread || row.sample_count < 0 || row.cost_missing_samples <> 0
     || row.cost_reported_samples <> row.sample_count
  then Incomplete
  else match row.sample_count, row.total_cost_usd with
  | 0, Observed.Absent -> No_turns
  | _, Observed.Value { data; _ } when row.sample_count > 0 && Float.is_finite data && data >= 0. ->
      Measured data
  | _, (Observed.Value _ | Observed.Absent | Observed.Loading _ | Observed.Unreported
       | Observed.Failed _) -> Incomplete

let window_cost row =
  match window_charge row with
  | Keeper_companies.Measured amount -> Some amount
  | No_turns | Incomplete -> None

let keeper_costs_24h_assoc t =
  match t.Runtime_state.keeper_costs with
  | Observed.Value { data; _ } when data.window_minutes = day_minutes ->
      Observed.map (fun (kc : Wire_keeper_costs.keeper_costs_window) ->
        List.map (fun (row : Wire_keeper_costs.keeper_cost_row) ->
          row.keeper_name, window_charge row) kc.rows) t.keeper_costs
  | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
  | Observed.Failed _ -> Observed.unreported

let keeper_attributed_spend_24h_usd t =
  Keeper_companies.total_cost (keeper_costs_24h_assoc t)

let spend_24h_breakdown t =
  let keeper_attributed_usd = keeper_attributed_spend_24h_usd t in
  let source, total_usd =
    match daily_turn_costs t with
    | Some measured -> measured
    | None when Observed.is_value keeper_attributed_usd ->
        Spend_keeper_turns_24h, keeper_attributed_usd
    | None -> Spend_unreported, Observed.unreported
  in
  { source; total_usd; keeper_attributed_usd }

let effective_spend_24h_usd t = (spend_24h_breakdown t).total_usd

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
          Spend_window_rolling { window_minutes = kc.window_minutes }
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
      Observed.bind r.total_cost_usd (fun _ ->
        if Option.is_some (window_cost r) then r.total_cost_usd else Observed.unreported))

let keeper_cost_24h_usd ~keeper t =
  match Observed.to_option t.Runtime_state.keeper_costs with
  | Some kc when kc.window_minutes <> day_minutes -> Observed.unreported
  | Some _ | None -> keeper_cost_usd ~keeper t

let keeper_tokens ~keeper t =
  keeper_cost_field ~keeper t (fun (r : Wire_keeper_costs.keeper_cost_row) ->
      Observed.bind r.total_tokens (fun tokens ->
        if not r.rows_unread && tokens >= 0 && r.sample_count > 0
           && r.tokens_missing_samples = 0 && r.tokens_reported_samples = r.sample_count
        then r.total_tokens else Observed.unreported))

let window_label ~window_minutes =
  if window_minutes mod 60 = 0 then Printf.sprintf "%dh" (window_minutes / 60)
  else Printf.sprintf "%dm" window_minutes

let keeper_costs_window_label t =
  match Observed.to_option t.Runtime_state.keeper_costs with
  | Some kc -> Some (window_label ~window_minutes:kc.window_minutes)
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
            ; cost_linked_to_turns = k.cost_complete && k.manual_rows = 0 && k.raw_only_turns = 0
            ; partial_cost = not k.cost_complete && Option.is_some k.cost_subtotal_usd
            ; cost_usd = k.cost_subtotal_usd })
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
                ; cost_linked_to_turns = (match window_charge r with
                    | Keeper_companies.No_turns | Measured _ -> true
                    | Incomplete -> false)
                ; partial_cost = false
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
      let monthly = Observed.is_value t.Runtime_state.efficiency in
      let complete = List.for_all (fun (m : keeper_spend_row) ->
        if monthly then Option.is_some m.cost_usd && not m.partial_cost
        else m.cost_linked_to_turns) members in
      let total_cost_usd =
        if not monthly && not complete then None
        else
          match List.filter_map (fun (m : keeper_spend_row) -> m.cost_usd) members with
          | [] -> None
          | costs -> List.fold_left (fun acc b -> Option.bind acc (fun a -> amount a b)) (Some 0.) costs
      in
      let partial_cost = Option.is_some total_cost_usd && not complete in
      let calls = sum plus 0 (fun m -> m.calls) in
      let turns = sum plus 0 (fun m -> m.turns) in
      let cost_linked_to_turns =
        List.for_all (fun (m : keeper_spend_row) -> m.cost_linked_to_turns) members
      in
      { company; total_cost_usd; calls; turns; cost_linked_to_turns; partial_cost; members } :: acc)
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

let cost_per_turn ~linked ~cost_usd ~turns =
  match cost_usd, turns with
  | Some cost, Some count when linked && count > 0 && Float.is_finite cost && cost >= 0. ->
    Some (cost /. float_of_int count)
  | (None | Some _), (None | Some _) -> None
