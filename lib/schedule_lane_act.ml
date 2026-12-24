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
