open Masc_tui_protocol
open Masc_tui_ui

let keeper (row : Wire_keeper_memory_health.keeper_memory_health_row) =
  match row.age_bins with
  | Some bins when row.snapshot_present && row.observed_facts <= row.facts
                   && row.derived_facts = row.facts - row.observed_facts ->
    let debit remaining count =
      if count >= 0 && count <= remaining then remaining - count else -1
    in
    if Array.fold_left debit row.facts bins = 0 && Result.is_ok (Memory_charts.tier_counts bins)
    then Some bins else None
  | Some _ | None -> None

let fleet rows =
  let rec collect histograms observed derived = function
    | [] ->
      Memory_charts.aggregate_fleet_age_bins histograms
      |> Option.map (fun bins -> bins, (observed, derived))
    | (row : Wire_keeper_memory_health.keeper_memory_health_row) :: more ->
      match keeper row with
      | Some bins when row.facts <= Int.max_int - observed - derived ->
        collect (bins :: histograms) (observed + row.observed_facts)
          (derived + row.derived_facts) more
      | None when row.facts = 0 && row.observed_facts = 0 && row.derived_facts = 0
                  && Option.is_none row.read_error ->
        collect histograms observed derived more
      | Some _ | None -> None
  in
  collect [] 0 0 rows
