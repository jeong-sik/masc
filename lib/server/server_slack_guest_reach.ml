(* See the interface. *)

module Routes = Slack_guest_routes
module Names = Keeper_slack_channel_names

let ( let* ) = Result.bind

let parsed ~what of_string text =
  Result.map_error
    (fun error -> Printf.sprintf "the %s %s is refused: %s" what text (Authz_id.error_to_string error))
    (of_string text)
;;

let reached ~team ~reader =
  let* team_id = parsed ~what:"Slack workspace id" Authz_types.Slack_team_id.of_string team in
  let* channels =
    List.fold_right
      (fun (channel, name) channels ->
         let* channels = channels in
         let* channel_id =
           parsed ~what:"Slack channel id" Authz_types.Slack_channel_id.of_string channel
         in
         Ok ((channel_id, name) :: channels))
      (Names.channels ~reader)
      (Ok [])
  in
  Ok (Routes.Reached { team_id; channels })
;;

let answer = function
  | Ok reach -> reach
  | Error detail -> Routes.Unreadable detail
;;

let of_keeper engine_name =
  let keeper_name = Authz_types.Engine_name.to_string engine_name in
  match Channel_gate_slack_state.of_keeper ~read_direct_messages:false ~keeper_name () with
  | Error error -> Routes.Unreadable (Channel_gate_binding_store.binding_store_error_to_string error)
  | Ok (Channel_gate_slack_state.Unreachable (_ : Slack_app.unreachable)) -> Routes.Not_reached
  | Ok (Channel_gate_slack_state.Through_own_app { team_id }) ->
    answer (reached ~team:team_id ~reader:(Names.Own_app { keeper_name }))
  | Ok
      (Channel_gate_slack_state.Through_rows
         { channels = (_ : string list)
         ; direct_messages = (_ : string list)
         ; app_not_started = (_ : Slack_app.not_started option)
         }) ->
    (match Slack_apps.workspace_id_for ~keeper_name with
     | None -> Routes.Not_reached
     | Some team -> answer (reached ~team ~reader:(Names.Shared_app_keeper { keeper_name })))
;;
