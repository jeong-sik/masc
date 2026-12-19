(* A sessionless guest, fork or patch walk is isolated by its base path and name, which do not
   reach a client that saves its sessions in the server's own home: the
   walk's input would stay there after the walk. Claude Code saves nothing
   of a sessionless input, Codex refuses [Native_none] first, and Agent Core
   keeps no vendor session. *)
let sessions_stay_in_server_home
    (input_source : Keeper_request_source.t)
    (execution : Runtime_execution.t)
  =
  match input_source, execution with
  | Keeper_request_source.Sessionless (Slack_guest | Fork_snapshot | Patch_walk), Runtime_execution.Acp { driver; _ } ->
    (match Runtime_acp_client.session_home driver with
     | Runtime_acp_client.Server_home -> true
     | Runtime_acp_client.Home_of_the_host | Runtime_acp_client.Home_from_the_caller -> false)
  | ( Keeper_request_source.Sessionless (Slack_guest | Fork_snapshot | Patch_walk)
    , ( Runtime_execution.Agent_core _ | Runtime_execution.Codex_app_server _
      | Runtime_execution.Claude_code _ ) )
  | Keeper_request_source.(Keeper_history _ | Sessionless Completion_review), _ -> false
;;

let can_run_fork ~keeper_name ~runtime_id =
  match Runtime.resolve_assignment_for_keeper ~keeper_name runtime_id with
  | `Missing | `Unavailable _ -> false
  | `Lane lane ->
    Runtime_lane.ordered_candidates_for ~keeper_name lane
    |> List.exists (fun id ->
      match Runtime.get_runtime_by_id id with
      | None -> false
      | Some candidate ->
        let execution = candidate.Runtime_instance.execution in
        Runtime_execution.own_tools_closed (Runtime_execution.own_tools ~measured:None execution)
        && not (sessions_stay_in_server_home (Sessionless Fork_snapshot) execution))
;;

let fork_route ~keeper_name =
  match Keeper_meta_contract.runtime_route_of_keeper_name keeper_name with
  | Some runtime_id as route when can_run_fork ~keeper_name ~runtime_id -> route
  | Some _ | None -> None
;;
