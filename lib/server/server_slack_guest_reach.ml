(* See the interface. *)

module Routes = Slack_guest_routes
module Names = Keeper_slack_channel_names

let ( let* ) = Result.bind

let parsed ~what of_string text =
  Result.map_error
    (fun error -> Printf.sprintf "the %s %s is refused: %s" what text (Authz_id.error_to_string error))
    (of_string text)
;;

let reached ~team ~keeper_name =
  let* team_id = parsed ~what:"Slack workspace id" Authz_types.Slack_team_id.of_string team in
  let* channels =
    List.fold_right
      (fun (channel, name) channels ->
         let* channels = channels in
         let* channel_id =
           parsed ~what:"Slack channel id" Authz_types.Slack_channel_id.of_string channel
         in
         Ok ((channel_id, name) :: channels))
      (Names.channels ~keeper_name)
      (Ok [])
  in
  Ok (Routes.Reached { team_id; channels })
;;

(* The reason names a path of the server (issue #50018): it goes to the log,
   and the owner reads only that the channels could not be read. *)
let unreadable ~keeper_name detail =
  Log.Server.warn "Slack guest card: the reach of keeper=%s cannot be read: %s" keeper_name detail;
  Routes.Unreadable
;;

let of_keeper engine_name =
  let keeper_name = Authz_types.Engine_name.to_string engine_name in
  match Channel_gate_slack_state.of_keeper ~keeper_name with
  | Channel_gate_slack_state.Unreachable (_ : Slack_app.unreachable) -> Routes.Not_reached
  | Channel_gate_slack_state.Through_own_app { team_id } -> (
    match reached ~team:team_id ~keeper_name with
    | Ok reach -> reach
    | Error detail -> unreadable ~keeper_name detail)
;;
