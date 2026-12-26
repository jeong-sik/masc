let wakes entry =
  match Keeper_registry.wakeup_cadence_sleeper_exact entry with
  | Keeper_registry.Cadence_sleeper_signaled -> true
  | Keeper_registry.Cadence_sleeper_missing
  | Keeper_registry.Cadence_sleeper_replaced
  | Keeper_registry.Cadence_sleeper_in_flight
  | Keeper_registry.Cadence_sleeper_awake
  | Keeper_registry.Cadence_sleeper_in_its_own_process
  | Keeper_registry.Cadence_sleeper_inactive _
  | Keeper_registry.Cadence_sleeper_lifecycle_denied _
  | Keeper_registry.Cadence_sleeper_lifecycle_reserved _ -> false
;;

let wake_sleepers_if_shorter ~base_path ~previous_interval_s ~new_interval_s =
  if new_interval_s < previous_interval_s
  then (
    let entries = Keeper_registry.all ~base_path () in
    let woken = List.filter wakes entries in
    Log.Keeper.info
      "Keepers wake every %d seconds instead of %d: woke %d of %d now"
      new_interval_s
      previous_interval_s
      (List.length woken)
      (List.length entries))
;;
