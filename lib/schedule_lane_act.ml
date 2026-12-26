let request_id (request : Schedule_domain.schedule_request) =
  match Schedule_payload_projection.dispatch_view_detailed request with
  | Ok (Schedule_payload_projection.Lane_act, _) ->
    Some (Schedule_occurrence_id.to_string (Schedule_runner.occurrence_id request))
  | Ok (Schedule_payload_projection.Keeper_wake, _) | Error _ -> None
;;

let may_have_begun config request =
  match request_id request with
  | None -> false
  | Some request_id ->
    Cancel_safe.protect ~on_exn:(fun (_ : exn) -> true) (fun () ->
      Lane_addon_action_dispatch.scheduled_act_may_have_started ~config ~request_id
      |> Result.value ~default:true)
;;

let acts_as (scheduler : Schedule_domain.actor) =
  match scheduler.kind with
  | Schedule_domain.Human_operator ->
    Lane_addon_sources.Operator_configuration, Keeper_access.caller_of_person scheduler.id
  | Schedule_domain.Automated_actor ->
    let caller =
      match Keeper_access.caller_of_keeper_turn scheduler.id with
      | Keeper_access.Unresolved_turn -> Keeper_access.caller_of_person scheduler.id
      | ( Keeper_access.Caller (_ : Auth_gate.authenticated)
        | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
        | Keeper_access.Operator_keeper_turn
        | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ) as turn -> turn
    in
    Lane_addon_sources.Keeper scheduler.id, caller
  | Schedule_domain.System -> Lane_addon_sources.Unauthenticated, Keeper_access.Unresolved_turn
;;
