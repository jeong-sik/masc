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
  calls : int;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_hit_pct : float Observed.t;
  cost_usd : float;
  cost_complete : bool;
  cost_per_turn_usd : float option;
}

type company_spend_row = {
  company : string;
  keeper_count : int;
  calls : int;
  turns : int;
  cost_usd : float;
  cost_complete : bool;
}

type company_spend_group = {
  company : string;
  total_cost_usd : float;
  cost_complete : bool;
  members : keeper_spend_row list;
}

let best_cache_hit_pct_of ~models_metrics ~runtime_metrics ~efficiency =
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
  let eff_pct =
    match Observed.to_option efficiency with
    | Some (e : Wire_keeper_efficiency.efficiency_month) -> e.fleet.fleet_cache_hit_pct
    | None -> Observed.unreported
  in
  first_val [ rt_pct; mdl_pct; eff_pct ]

let sync_efficiency_cache_pct t =
  let best =
    best_cache_hit_pct_of ~models_metrics:t.Runtime_state.models_metrics
      ~runtime_metrics:t.Runtime_state.runtime_metrics ~efficiency:t.Runtime_state.efficiency
  in
  if not (Observed.is_value best) then t
  else
    let efficiency =
      Observed.map
        (fun (eff : Wire_keeper_efficiency.efficiency_month) ->
          if Observed.is_value eff.fleet.fleet_cache_hit_pct then eff
          else
            {
              eff with
              fleet = { eff.fleet with fleet_cache_hit_pct = best };
            })
        t.Runtime_state.efficiency
    in
    { t with Runtime_state.efficiency }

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
  |> sync_efficiency_cache_pct

let apply_models_metrics ~observed_at models_metrics t =
  {
    t with
    Runtime_state.models_metrics =
      Observed.settle (Observed.answer ~observed_at models_metrics) t.Runtime_state.models_metrics;
  }
  |> sync_efficiency_cache_pct

let apply_runtime_metrics ~observed_at runtime_metrics t =
  {
    t with
    Runtime_state.runtime_metrics =
      Observed.settle (Observed.answer ~observed_at runtime_metrics) t.Runtime_state.runtime_metrics;
  }
  |> sync_efficiency_cache_pct

let apply_runtime_resolved ~observed_at (snap : Wire_runtime_resolved.runtime_resolved_snapshot) t =
  {
    t with
    Runtime_state.runtime_resolved =
      Observed.settle (Observed.answer ~observed_at snap) t.Runtime_state.runtime_resolved;
  }
let map_models f t = { t with Runtime_state.models = f t.Runtime_state.models }

let effective_cache_hit_pct t =
  best_cache_hit_pct_of ~models_metrics:t.Runtime_state.models_metrics
    ~runtime_metrics:t.Runtime_state.runtime_metrics ~efficiency:t.Runtime_state.efficiency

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

let keeper_attributed_spend_24h_usd t =
  match t.Runtime_state.keeper_costs with
  | Observed.Value { data; observed_at; _ } ->
      let sum, seen =
        List.fold_left
          (fun (acc, any) (row : Wire_keeper_costs.keeper_cost_row) ->
            match Observed.to_option row.total_cost_usd with
            | Some c when Float.is_finite c -> (acc +. c, true)
            | Some _ | None -> (acc, any))
          (0.0, false) data.rows
      in
      if seen then Observed.known ~observed_at sum else Observed.unreported
  | Observed.Loading _ | Observed.Absent | Observed.Unreported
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
  | Some eff when eff.keepers <> [] -> (
      match eff.window_kind with
      | Some Wire_keeper_efficiency.Efficiency_month_complete ->
          Spend_window_month_complete
            { month = eff.month; days_covered = eff.days_covered }
      | Some Wire_keeper_efficiency.Efficiency_month_mtd | None ->
          Spend_window_mtd
            { month = eff.month; days_covered = eff.days_covered })
  | Some _ | None -> (
      match Observed.to_option t.Runtime_state.keeper_costs with
      | Some kc when kc.rows <> [] ->
          Spend_window_24h { window_minutes = kc.window_minutes }
      | Some _ | None -> Spend_window_none)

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
  let grouped = Keeper_companies.group_by_company ks in
  let resolved = Hashtbl.create (max 16 (List.length ks)) in
  List.iter
    (fun (g : Keeper_companies.company_group) ->
      List.iter
        (fun (k : Wire_keepers_roster.keeper_summary) ->
          Hashtbl.replace resolved k.name g.company)
        g.keepers)
    grouped;
  let keeper_companies =
    List.fold_left
      (fun acc (k : Wire_keepers_roster.keeper_summary) ->
        let from_group = Hashtbl.find_opt resolved k.name in
        let raw_c = String.trim k.company in
        let has_explicit_company =
          (not (String.equal raw_c ""))
          && (not (String.equal (String.lowercase_ascii raw_c) "ungrouped"))
          && not (String.equal raw_c "Other")
        in
        let comp =
          match from_group with
          | Some g when not (String.equal g "Other") -> g
          | Some _ | None ->
              if has_explicit_company then raw_c else "Other"
        in
        Runtime_state.String_map.add k.name comp acc)
      Runtime_state.String_map.empty ks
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
  let c = Float.compare b.cost_usd a.cost_usd in
  if c <> 0 then c
  else
    let cc = Int.compare b.calls a.calls in
    if cc <> 0 then cc else String.compare a.keeper b.keeper

let keeper_spend_rows t : keeper_spend_row list =
  let company_of name =
    match Runtime_state.String_map.find_opt name t.Runtime_state.keeper_companies with
    | Some c -> c
    | None ->
        Option.value ~default:"Other"
          (Wire_keepers_roster.classify_company_single ~group:None name)
  in
  let raw =
    match Observed.to_option t.Runtime_state.efficiency with
    | Some eff when eff.keepers <> [] ->
        List.map
          (fun (k : Wire_keeper_efficiency.keeper_efficiency_row) : keeper_spend_row ->
            {
              keeper = k.keeper;
              company = company_of k.keeper;
              calls = k.calls;
              turns = k.turns;
              input_tokens = k.input_tokens;
              output_tokens = k.output_tokens;
              cache_paired_read_tokens = k.cache_paired_read_tokens;
              cache_paired_input_tokens = k.cache_paired_input_tokens;
              cache_hit_pct = k.cache_hit_pct;
              cost_usd = k.cost_usd;
              cost_complete = k.cost_complete;
              cost_per_turn_usd =
                (if k.turns > 0 then Some (k.cost_usd /. Float.of_int k.turns)
                else None);
            })
          eff.keepers
        |> List.stable_sort compare_keeper_spend
    | Some _ | None -> (
        match Observed.to_option t.Runtime_state.keeper_costs with
        | None -> []
        | Some kc ->
            List.map
              (fun (r : Wire_keeper_costs.keeper_cost_row) : keeper_spend_row ->
                let cost_usd =
                  Option.value ~default:0.0 (Observed.to_option r.total_cost_usd)
                in
                let tok =
                  Option.value ~default:0 (Observed.to_option r.total_tokens)
                in
                {
                  keeper = r.keeper_name;
                  company = company_of r.keeper_name;
                  calls = r.sample_count;
                  turns = r.sample_count;
                  input_tokens = tok;
                  output_tokens = 0;
                  cache_paired_read_tokens = None;
                  cache_paired_input_tokens = None;
                  cache_hit_pct = Observed.unreported;
                  cost_usd;
                  cost_complete =
                    Option.is_some (Observed.to_option r.total_cost_usd)
                    && r.cost_missing_samples = 0
                    && not r.rows_unread;
                  cost_per_turn_usd =
                    (if r.sample_count > 0 then
                       Some (cost_usd /. Float.of_int r.sample_count)
                    else None);
                })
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
      let total_cost_usd =
        List.fold_left
          (fun s (m : keeper_spend_row) -> s +. m.cost_usd)
          0.0 members
      in
      let cost_complete = List.for_all (fun (m : keeper_spend_row) -> m.cost_complete) members in
      { company; total_cost_usd; cost_complete; members } :: acc)
    comp_tbl []
  |> List.sort (fun (a : company_spend_group) (b : company_spend_group) ->
         let c = Float.compare b.total_cost_usd a.total_cost_usd in
         if c <> 0 then c else String.compare a.company b.company)

let keeper_spend_display_rows t : keeper_spend_row list =
  List.concat_map
    (fun (g : company_spend_group) -> g.members)
    (grouped_keeper_spend_rows t)

let selected_keeper_spend_row t =
  let rows = keeper_spend_display_rows t in
  List.nth_opt rows (Text_util.clamp_index (List.length rows) t.Runtime_state.selected_index)

let company_spend_rollups t =
  let rows = keeper_spend_rows t in
  let tbl : (string, int * int * int * float * bool) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (r : keeper_spend_row) ->
      let kc, calls, turns, cost, complete =
        match Hashtbl.find_opt tbl r.company with
        | Some v -> v
        | None -> (0, 0, 0, 0.0, true)
      in
      Hashtbl.replace tbl r.company
        (kc + 1, calls + r.calls, turns + r.turns, cost +. r.cost_usd,
         complete && r.cost_complete))
    rows;
  Hashtbl.fold
    (fun company (keeper_count, calls, turns, cost_usd, cost_complete) acc ->
      { company; keeper_count; calls; turns; cost_usd; cost_complete } :: acc)
    tbl []
  |> List.sort (fun a b ->
         let c = Float.compare b.cost_usd a.cost_usd in
         if c <> 0 then c else String.compare a.company b.company)
