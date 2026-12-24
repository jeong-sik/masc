open Masc_tui_protocol

let keeper (row : Wire_keeper_memory_health.keeper_memory_health_row) =
  match row.age_bins with
  | Some bins when row.snapshot_present && row.observed_facts <= row.facts
                   && row.derived_facts = row.facts - row.observed_facts
                   && Keeper_memory_age_bins.total bins = row.facts -> Some bins
  | Some _ | None -> None

let fleet rows =
  let rec collect counted observed derived = function
    | [] -> Option.map (fun bins -> bins, (observed, derived)) counted
    | (row : Wire_keeper_memory_health.keeper_memory_health_row) :: more ->
      match keeper row with
      | Some bins when row.facts <= Int.max_int - observed - derived ->
        let counted =
          Option.fold counted ~none:bins ~some:(Keeper_memory_age_bins.add bins)
        in
        collect (Some counted) (observed + row.observed_facts)
          (derived + row.derived_facts) more
      | None when row.facts = 0 && row.observed_facts = 0 && row.derived_facts = 0
                  && Option.is_none row.read_error ->
        collect counted observed derived more
      | Some _ | None -> None
  in
  collect None 0 0 rows
