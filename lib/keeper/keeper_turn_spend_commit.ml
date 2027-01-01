type error =
  | Keeper_removed
  | Commit_rejected of Keeper_owner_registry.command_error
  | Cost_observation_rejected of Keeper_cost_coverage.error
  | Invalid_publication of string

let error_to_string = function
  | Invalid_publication detail -> "invalid resolved cost row: " ^ detail
  | Keeper_removed -> "Keeper Owner removed metadata during the turn commit"
  | Commit_rejected error -> Keeper_owner_registry.command_error_to_string error
  | Cost_observation_rejected error -> Keeper_cost_coverage.error_to_string error
;;

let count_turn (meta : Keeper_meta_contract.keeper_meta) =
  { meta with
    updated_at = Keeper_meta_contract.now_iso ()
  ; runtime =
      { meta.runtime with
        usage =
          { meta.runtime.usage with
            total_turns = meta.runtime.usage.total_turns + 1
          ; last_turn_ts = Time_compat.now ()
          }
      }
  }
;;

let commit
      ~config
      ~keeper_turn_id
      ~(before : Keeper_meta_contract.keeper_meta)
      ~attempt_spend
      ~settled_start
      after
  =
  let observed_at = Time_compat.now () in
  let recovery = Keeper_unsettled_spend.prepare settled_start
      ~cursor:before.runtime.usage_cursor ~observed_at in
  let resolved, usage_cursor =
    Keeper_turn_spend.resolve
      ~cursor:(Keeper_unsettled_spend.cursor recovery) ~observed_at attempt_spend
  in
  let open Result.Syntax in
  let events = Keeper_turn_spend_ledger.attempts ~agent_name:before.name
      ~trace_id:(Keeper_id.Trace_id.to_string before.runtime.trace_id)
      ~keeper_turn_id resolved in
  let* usage_cursor, publication =
    Keeper_unsettled_spend.stage recovery ~agent_name:before.name
      ~cursor:usage_cursor ~live:resolved events
    |> Result.map_error (fun e -> Invalid_publication e)
  in
  let accounted = Keeper_unsettled_spend.readings recovery @ resolved in
  let after = Keeper_unified_metrics.with_attempt_spend after ~resolved:accounted ~usage_cursor in
  let* cost = Keeper_turn_spend.cost_coverage ~resolved:accounted attempt_spend
    |> Result.map_error (fun error -> Cost_observation_rejected error) in
  let* total_cost_usd = Keeper_cost_coverage.add after.runtime.usage.total_cost_usd cost
    |> Result.map_error (fun error -> Cost_observation_rejected error) in
  let after = Keeper_meta_contract.map_usage
    (fun usage -> {usage with total_cost_usd}) after in
  match
    Keeper_owner_registry.commit_turn_runtime
      ~base_path:config.Workspace.base_path
      ~keeper_name:before.name
      ~before
      ~after
  with
  | Error error -> Error (Commit_rejected error)
  | Ok None -> Error Keeper_removed
  | Ok (Some committed) ->
    Keeper_unified_metrics_support.record_keeper_total_cost_usd
      ~keeper_name:committed.name
      ~total_cost_usd:committed.runtime.usage.total_cost_usd.known_cost_usd;
    let masc_root = Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path in
    (match Keeper_unsettled_spend.publish ~masc_root publication, settled_start with
     | Ok (), Some start -> Keeper_unsettled_spend.record_committed start
     | Ok (), None | Error _, _ -> ());
    Ok committed
;;
