module Laws = Outside_text_laws

type principal = Outside_text_writer.principal

let slack_route_decision ~keeper_name (route : Keeper_continuation_channel.t option) =
  match route with
  | Some
      (Keeper_continuation_channel.Slack
         { sender_team_id; user_id; team_id; channel_id; direct_messages_team_id; _ }) ->
    let place =
      match direct_messages_team_id with
      | Some (_ : string) -> Slack_sender_access.Direct_message
      | None -> Slack_sender_access.Channel { team_id; channel_id }
    in
    Some
      (Slack_sender_access.decide
         (Runtime_account_access.keeper_access_environment ())
         ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~place)
  | Some
      ( Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ )
  | None -> None
;;

type chat_writer = Authz_types.User_id.t Slack_turn_admission_laws.writer

let chat_writer ~keeper_name route : chat_writer =
  match slack_route_decision ~keeper_name route with
  | None -> Slack_turn_admission_laws.Not_slack
  | Some (Slack_sender_access.Linked_and_allowed person) -> Slack_turn_admission_laws.Allowed person
  | Some (Slack_sender_access.Guest { grant = _; linked = _ }) -> Slack_turn_admission_laws.Guest
  | Some
      ( Slack_sender_access.Not_linked
      | Slack_sender_access.Linked_not_allowed (_ : Slack_sender_access.refusal)
      | Slack_sender_access.Guest_refused { linked = _; refusal = _ } ) ->
    Slack_turn_admission_laws.Refused
  | Some (Slack_sender_access.Zone_uncertain (_ : Authz_zone.uncertain)) ->
    Slack_turn_admission_laws.Zone_unreadable
  | Some Slack_sender_access.Links_not_in_force -> Slack_turn_admission_laws.Links_off
  | Some Slack_sender_access.No_access_environment -> Slack_turn_admission_laws.No_environment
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
     (* A guest is no person of the account log that this turn may act
        for, whatever its link: the turn has nobody to act for. *)
     | Keeper_input_speaker.Person (Keeper_input_speaker.Guest _) -> Laws.Unverified_channel_person
     | Keeper_input_speaker.Person (Keeper_input_speaker.Keeper _) -> Laws.Keeper_sender Laws.Nobody
     | Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session _) -> Laws.Agent_session)
  (* A guest's turn of a person's Keeper reads its speaker as an operator
     Keeper's turn does, and a guest there is nobody to act for. *)
  | Keeper_turn_driver.Person_keeper_guest_turn _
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
     | Keeper_input_speaker.Person (Keeper_input_speaker.Guest _) -> Laws.Unverified_channel_person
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

let of_turn ~walk_owner ~turn_speaker ~dashboard_sender ~chat_writer =
  let channel_person () =
    match Lazy.force chat_writer with
    | Slack_turn_admission_laws.Allowed person -> Some person
    | Slack_turn_admission_laws.Guest
    | Slack_turn_admission_laws.Refused
    | Slack_turn_admission_laws.Zone_unreadable
    | Slack_turn_admission_laws.Links_off
    | Slack_turn_admission_laws.No_environment
    | Slack_turn_admission_laws.Not_slack -> None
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
