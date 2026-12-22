module Laws = Outside_text_laws

type principal = Outside_text_writer.principal

let slack_route_decision ~keeper_name (route : Keeper_continuation_channel.t option) =
  match route with
  | Some
      (Keeper_continuation_channel.Slack
         { sender_team_id; user_id; team_id; channel_id; direct_messages_team_id; registration; _ }) ->
    (match Slack_apps.open_keeper_bot ~keeper_name with
     | Some (bot, _) when Slack_sender_access.route_matches ~workspace:bot.team_id
                             ~direct_messages_team_id ~team_id ->
       let place =
         match direct_messages_team_id with
         | Some _ -> Slack_sender_access.Direct_message (Some bot.team_id)
         | None -> Slack_sender_access.Channel { team_id; channel_id }
       in
       Some
         (Slack_sender_access.decide_saved ~registration
            (Runtime_account_access.keeper_access_environment ())
            ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~place)
     | None | Some _ -> Some Slack_sender_access.Wrong_installation)
  | Some
      ( Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ )
  | None -> None
;;

let speaker ~(walk_owner : Keeper_turn_driver.walk_owner)
    ~(input_speaker : Keeper_input_speaker.t) ~dashboard_sender ~accounts_off ~channel_person
  : Authz_types.User_id.t Laws.speaker
  =
  match walk_owner with
  | Keeper_turn_driver.Person_keeper_turn { owner; _ } ->
    (match input_speaker with
     | Keeper_input_speaker.Host_prompt (Keeper_input_speaker.Autonomous_wake _) ->
       Laws.Autonomous_wake (Some owner)
     | Keeper_input_speaker.Host_prompt Keeper_input_speaker.Official_client_resume ->
       Laws.Resumed (Laws.Person owner)
     | Keeper_input_speaker.Person Keeper_input_speaker.Owner -> Laws.Dashboard (Some owner, false)
     | Keeper_input_speaker.Person (Keeper_input_speaker.External _) ->
       Laws.Linked_channel_person owner
     | Keeper_input_speaker.Person (Keeper_input_speaker.Keeper _) -> Laws.Keeper_sender Laws.Nobody
     | Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session _) -> Laws.Agent_session)
  | Keeper_turn_driver.Fleet_keeper_turn _ | Keeper_turn_driver.Fork_walk _
  | Keeper_turn_driver.Patch_walk _ | Keeper_turn_driver.Guest_walk _
  | Keeper_turn_driver.One_shot_walk ->
    (match input_speaker with
     | Keeper_input_speaker.Host_prompt (Keeper_input_speaker.Autonomous_wake _) ->
       Laws.Autonomous_wake None
     | Keeper_input_speaker.Host_prompt Keeper_input_speaker.Official_client_resume ->
       Laws.Resumed Laws.Nobody
     | Keeper_input_speaker.Person Keeper_input_speaker.Owner ->
       (match dashboard_sender with
        | Some person -> Laws.Dashboard (Some person, false)
        | None -> Laws.Dashboard (None, accounts_off ()))
     | Keeper_input_speaker.Person (Keeper_input_speaker.External _) ->
       (match channel_person () with
        | Some person -> Laws.Linked_channel_person person
        | None -> Laws.Unverified_channel_person)
     | Keeper_input_speaker.Person (Keeper_input_speaker.Keeper _) -> Laws.Keeper_sender Laws.Nobody
     | Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session _) -> Laws.Agent_session)
;;

let accounts_off () =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access -> true
  | Runtime_account_access.No_keeper_access -> false
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> false
     | Ok trusted ->
       (match (trusted :> Authz_zone.snapshot).Authz_zone.state.Authz_state.mode with
        | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
          true
        | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) -> false))
;;

(* The dashboard person is judged again when the turn opens, as a Slack
   sender is: a person disabled while the message waited works for nobody.
   Without a zone to read, nobody is judged active. *)
let dashboard_sender_now = function
  | None -> None
  | Some person ->
    (match Runtime_account_access.keeper_access_environment () with
     | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access ->
       None
     | Runtime_account_access.Multi_account_zone zone ->
       (match Authz_zone.read zone with
        | Error (_ : Authz_zone.uncertain) -> None
        | Ok trusted ->
          let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          if Authz_principal_state.is_active state.Authz_state.principals person
          then Some person
          else None))
;;

type turn_speaker =
  | Spoke of Keeper_input_speaker.t
  | Resumes of Keeper_input_speaker.t

let of_turn ~keeper_name ~walk_owner ~turn_speaker ~dashboard_sender ~continuation_channel =
  let channel_person () =
    match slack_route_decision ~keeper_name continuation_channel with
    | Some (Slack_sender_access.Linked_and_allowed person) -> Some person
    | Some
        ( Slack_sender_access.Not_linked
        | Slack_sender_access.Linked_not_allowed (_ : Slack_sender_access.refusal)
        | Slack_sender_access.Guest { grant = _; linked = _ }
        | Slack_sender_access.Guest_refused { linked = _; refusal = _ }
        | Slack_sender_access.Test_operator
        | Slack_sender_access.Zone_uncertain (_ : Authz_zone.uncertain)
        | Slack_sender_access.No_access_environment
        | Slack_sender_access.Wrong_installation )
    | None -> None
  in
  let dashboard_sender = dashboard_sender_now dashboard_sender in
  let principal_of_speaker input_speaker =
    Laws.principal_of
      (speaker ~walk_owner ~input_speaker ~dashboard_sender ~accounts_off ~channel_person)
  in
  match turn_speaker with
  | Spoke input_speaker -> principal_of_speaker input_speaker
  | Resumes resumed -> Laws.principal_of (Laws.Resumed (principal_of_speaker resumed))
;;
