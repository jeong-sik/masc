(* Every client runs a fork without its own tools and keeps none of its input:
   Claude Code and Codex save no session of it, an ACP client saves it in a
   folder that goes with its host, and Agent Core has no session. So a loaded
   candidate is all a fork needs. *)
let has_loaded_candidate ~keeper_name ~runtime_id =
  match Runtime.resolve_assignment_for_keeper ~keeper_name runtime_id with
  | `Missing | `Unavailable _ -> false
  | `Lane lane ->
    Runtime_lane.ordered_candidates_for ~keeper_name lane
    |> List.exists (fun id -> Option.is_some (Runtime.get_runtime_by_id id))
;;

let fork_route ~keeper_name =
  match Keeper_meta_contract.runtime_route_of_keeper_name keeper_name with
  | Some runtime_id as route when has_loaded_candidate ~keeper_name ~runtime_id -> route
  | Some _ | None -> None
;;
