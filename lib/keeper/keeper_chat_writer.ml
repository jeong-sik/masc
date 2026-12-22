module Laws = Slack_turn_admission_laws

type t = Authz_types.User_id.t Laws.writer

let read ~queued ~keeper_name (route : Keeper_continuation_channel.t option) : t =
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
        Slack_sender_access.decide
          (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~place
      | None | Some _ -> Slack_sender_access.Wrong_installation
    in
    if decision = Slack_sender_access.Wrong_installation then
      Log.Keeper.warn "Slack route rejected keeper=%s reason=%s" keeper_name
        (Slack_sender_access.decision_code decision);
    let open Slack_sender_access in
    (match decision with
     | Zone_uncertain _ -> Laws.Zone_unreadable
     | current when not (same_invitation ~keeper:keeper_name registration current) ->
       Laws.Refused
     | Linked_and_allowed person -> Laws.Allowed person
     | Guest _ when queued && Option.is_none registration -> Laws.Refused
     | Guest _ -> Laws.Guest
     | Not_linked | Linked_not_allowed _ | Guest_refused _ | Wrong_installation -> Laws.Refused
     | Test_operator -> Laws.Links_off
     | No_access_environment -> Laws.No_environment)
  | Some
      ( Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ )
  | None -> Laws.Not_slack
;;

let of_route ~keeper_name route = read ~queued:false ~keeper_name route
let for_queued_turn ~keeper_name route = read ~queued:true ~keeper_name (Some route)

type no_posts =
  | To_a_guest
  | To_someone_refused
  | To_someone_unread

let takes_posts ~keeper_name route =
  match of_route ~keeper_name route with
  | Laws.Allowed _ | Laws.Links_off | Laws.Not_slack -> Ok ()
  | Laws.Guest -> Error To_a_guest
  | Laws.Refused ->
    (match route with
     | Some origin when
         Slack_sender_access.may_post_observation
           (Runtime_account_access.keeper_access_environment ()) ~keeper:keeper_name origin ->
       Ok ()
     | None | Some _ -> Error To_someone_refused)
  | Laws.Zone_unreadable | Laws.No_environment -> Error To_someone_unread
;;
