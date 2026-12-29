module Laws = Slack_turn_admission_laws

type t = Authz_types.User_id.t Laws.writer

let slack_route_decision ~keeper_name (route : Keeper_continuation_channel.t option) =
  match route with
  | Some
      (Keeper_continuation_channel.Slack
         { sender_team_id; user_id; team_id; channel_id; direct_messages_team_id; registration; _ }) ->
    let decision =
      match Slack_apps.open_keeper_bot ~keeper_name with
      | Some (bot, _) when Slack_sender_access.route_matches ~workspace:bot.team_id
                              ~direct_messages_team_id ~team_id ->
        let place =
          match direct_messages_team_id with
          | Some _ -> Slack_sender_access.Direct_message (Some bot.team_id)
          | None -> Slack_sender_access.Channel { team_id; channel_id }
        in
        Slack_sender_access.decide_saved ~registration
          (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~place
      | None | Some _ -> Slack_sender_access.Wrong_installation
    in
    if decision = Slack_sender_access.Wrong_installation then
      Log.Keeper.warn "Slack route rejected keeper=%s reason=%s" keeper_name
        (Slack_sender_access.decision_code decision);
    Some decision
  | Some
      ( Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ )
  | None -> None
;;

let of_route ~keeper_name route : t =
  match slack_route_decision ~keeper_name route with
  | None -> Laws.Not_slack
  | Some (Slack_sender_access.Linked_and_allowed person) -> Laws.Allowed person
  | Some (Slack_sender_access.Guest { grant = _; linked = _ }) -> Laws.Guest
  | Some
      ( Slack_sender_access.Not_linked
      | Slack_sender_access.Wrong_installation
      | Slack_sender_access.Linked_not_allowed (_ : Slack_sender_access.refusal)
      | Slack_sender_access.Guest_refused { linked = _; refusal = _ } ) -> Laws.Refused
  | Some (Slack_sender_access.Zone_uncertain _ | Mention_path_unread Storage_unavailable) ->
    Laws.Zone_unreadable
  | Some (Slack_sender_access.Mention_path_unread Wiring_rejected) -> Laws.Refused
  | Some Slack_sender_access.Test_operator -> Laws.Links_off
  | Some Slack_sender_access.No_access_environment -> Laws.No_environment
;;

let for_queued_turn ~clock ~keeper_name (route : Keeper_continuation_channel.t) =
  match route with
  | Slack _ ->
    (* Discovery and hello run on separate fibers. This wait belongs to
       the already admitted operation, never to a socket or a tool. *)
    Slack_apps.await_delivery_token ~clock ~keeper_name
    |> Result.map (fun _ -> of_route ~keeper_name (Some route))
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    Ok Laws.Not_slack
;;

type no_posts =
  | To_a_guest
  | To_someone_refused
  | To_someone_unread

let takes_posts ~keeper_name route =
  match of_route ~keeper_name route with
  | (Laws.Allowed _ | Laws.Links_off | Laws.Not_slack) as writer -> Ok writer
  | Laws.Guest -> Error To_a_guest
  | Laws.Refused ->
    (* The route of an observed channel message names no workspace of its
       writer, so it admits nobody by itself. *)
    let observed =
      Slack_sender_access.observation_writer
        (Runtime_account_access.keeper_access_environment ()) ~keeper:keeper_name
    in
    (match Option.bind route observed with
     | Some owner -> Ok (Laws.Allowed owner)
     | None -> Error To_someone_refused)
  | Laws.Zone_unreadable | Laws.No_environment -> Error To_someone_unread
;;

type release_post =
  Keeper_continuation_channel.t -> draft:string -> (unit, string) result
