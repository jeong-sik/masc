module Laws = Outside_text_laws

type person = Authz_types.User_id.t
type identity = (person, string) Laws.identity
type principal = person Laws.principal

let non_blank = function
  | Some value when not (String.equal (String.trim value) "") -> Some value
  | Some _ | None -> None
;;

let slack_writer ~team_id ~user_id ~bot_id : identity =
  match non_blank bot_id, non_blank user_id with
  | Some bot, (Some _ | None) -> Laws.Bot_app bot
  | None, Some user -> Laws.Slack_account (non_blank team_id, user)
  | None, None -> Laws.Unknown_writer
;;

type facts =
  | Unread
  | Snapshot of
      { trusted : Authz_zone.trusted
      ; keeper : Authz_types.Engine_name.t option
      ; channel : Authz_slack_guest.channel option
      }

let state_of (trusted : Authz_zone.trusted) = (trusted :> Authz_zone.snapshot).Authz_zone.state

let read_facts environment ~keeper ~place =
  match environment with
  | Runtime_account_access.No_keeper_access | Runtime_account_access.Test_operator_access -> Unread
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> Unread
     | Ok trusted ->
       (match (state_of trusted).Authz_state.mode with
        | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
          Unread
        | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) ->
          (* A Keeper name no grant can hold has no guests. *)
          Snapshot
            { trusted
            ; keeper = Result.to_option (Authz_types.Engine_name.of_string keeper)
            ; channel = Slack_sender_access.granted_channel place
            }))
;;

let at_place facts ~place =
  match facts with
  | Unread -> Unread
  | Snapshot snapshot -> Snapshot { snapshot with channel = Slack_sender_access.granted_channel place }
;;

let guest_fact trusted ~keeper ~channel ~team_id ~slack_user_id : person Laws.account_fact =
  match keeper with
  | None -> Laws.No_grant
  | Some engine_name ->
    (match Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id ~channel with
     | Ok (_ : Authz_types.Slack_guest_grant_id.t) -> Laws.Admitted_guest
     | Error
         ( Authz_slack_guest.Not_a_guest
         | Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t)
         | Authz_slack_guest.Channel_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t)
         | Authz_slack_guest.Owner_inactive (_ : person)
         | Authz_slack_guest.Owner_revocation_pending (_ : person) ) -> Laws.No_grant)
;;

let account_fact facts ~team ~user : person Laws.account_fact =
  match facts with
  | Unread -> Laws.Not_read
  | Snapshot { trusted; keeper; channel } ->
    (match Slack_sender_access.account ~sender_team_id:(Some team) ~sender_user_id:user with
     | None -> Laws.No_grant
     | Some (team_id, slack_user_id) ->
       (match Authz_slack_link.owner trusted ~team_id ~slack_user_id with
        | Ok person -> Laws.Linked (person, true)
        | Error
            ( Authz_slack_link.Link_revocation_pending person
            | Authz_slack_link.Principal_inactive person
            | Authz_slack_link.Principal_revocation_pending person ) -> Laws.Linked (person, false)
        | Error Authz_slack_link.Not_linked ->
          guest_fact trusted ~keeper ~channel ~team_id ~slack_user_id))
;;

type writer =
  | Principal
  | Standing of Laws.standing

let writer facts principal identity =
  match
    Laws.standing_of Authz_types.User_id.equal
      (fun team user -> account_fact facts ~team ~user)
      principal identity
  with
  | None -> Principal
  | Some standing -> Standing standing
;;

let writer_label = function
  | Principal -> "principal"
  | Standing Laws.Linked_person -> "linked_person"
  | Standing Laws.Guest -> "guest"
  | Standing Laws.Stranger -> "stranger"
  | Standing Laws.Bot -> "bot"
  | Standing Laws.Web -> "web"
  | Standing Laws.Addon_outside -> "addon_outside"
  | Standing Laws.Workspace_file -> "workspace_file"
  | Standing Laws.Unknown -> "unknown"
;;
