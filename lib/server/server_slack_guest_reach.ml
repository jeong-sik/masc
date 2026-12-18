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
  let* named =
    Result.map_error Channel_gate_binding_store.binding_store_error_to_string (Names.channels ~reader)
  in
  let* channels =
    List.fold_right
      (fun (channel, name) channels ->
         let* channels = channels in
         let* channel_id =
           parsed ~what:"Slack channel id" Authz_types.Slack_channel_id.of_string channel
         in
         Ok ((channel_id, name) :: channels))
      named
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

let answer ~keeper_name = function
  | Ok reach -> reach
  | Error detail -> unreadable ~keeper_name detail
;;

let of_keeper engine_name =
  let keeper_name = Authz_types.Engine_name.to_string engine_name in
  match Channel_gate_slack_state.of_keeper ~keeper_name () with
  | Error error ->
    unreadable ~keeper_name (Channel_gate_binding_store.binding_store_error_to_string error)
  | Ok (Channel_gate_slack_state.Unreachable (_ : Slack_app.unreachable)) -> Routes.Not_reached
  | Ok (Channel_gate_slack_state.Through_own_app { team_id }) ->
    answer ~keeper_name (reached ~team:team_id ~reader:(Names.Own_app { keeper_name }))
  | Ok
      (Channel_gate_slack_state.Through_rows
         { channels = []; direct_messages = []; app_not_started = (_ : Slack_app.not_started option) })
    ->
    (* No row sends the shared app's messages to this Keeper. *)
    Routes.Not_reached
  | Ok
      (Channel_gate_slack_state.Through_rows
         { channels = (_ : string list)
         ; direct_messages = (_ : string list)
         ; app_not_started = (_ : Slack_app.not_started option)
         }) ->
    (* The shared app's own entry, not the Keeper's route read again: an app
       file added since [of_keeper] would otherwise pair its workspace with
       the shared app's channels. *)
    (match (Slack_apps.find Slack_app.Shared).workspace_id with
     | None -> Routes.Not_reached
     | Some team -> answer ~keeper_name (reached ~team ~reader:(Names.Shared_app_keeper { keeper_name })))
;;
