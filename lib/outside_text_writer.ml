module Laws = Outside_text_laws
module Wire = Connector_choice.Wire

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

let discord_user ~bot_user_id ~webhook user =
  let marked =
    match Wire.field "bot" user with
    | Some (`Bool marked) -> marked
    | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) | None -> false
  in
  Option.map
    (fun id ->
       let own = Option.fold ~none:false ~some:(String.equal id) bot_user_id in
       Laws.poster_of own marked webhook, id)
    (Wire.string "id" user)
;;

let discord_author ~bot_user_id message =
  let webhook = Option.is_some (Wire.string "webhook_id" message) in
  Option.bind (Wire.field "author" message) (discord_user ~bot_user_id ~webhook)
;;

let discord_member member =
  Option.bind (Wire.field "user" member) (discord_user ~bot_user_id:None ~webhook:false)
;;

type facts =
  | Accounts_off
  | Unread
  | Uncertain of Authz_zone.uncertain
  | Snapshot of
      { trusted : Authz_zone.trusted
      ; keeper : Authz_types.Engine_name.t option
      ; installed : bool Lazy.t
      }

let state_of (trusted : Authz_zone.trusted) = (trusted :> Authz_zone.snapshot).Authz_zone.state

let read_facts environment ~keeper =
  match environment with
  | Runtime_account_access.No_keeper_access -> Unread
  | Runtime_account_access.Test_operator_access -> Accounts_off
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error why -> Uncertain why
     | Ok trusted ->
       (match (state_of trusted).Authz_state.mode with
        | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
          Accounts_off
        | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) ->
          Snapshot
            { trusted
            ; keeper = Result.to_option (Authz_types.Engine_name.of_string keeper)
            ; installed = lazy (Option.is_some (Slack_sender_access.installed_workspace trusted ~keeper))
            }))
;;

let guest_or trusted ~keeper ~team_id ~slack_user_id fallback : person Laws.account_fact =
  match keeper with
  | None -> fallback
  | Some engine_name ->
    (match Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id with
     | Ok (_ : Authz_types.Slack_guest_grant_id.t) -> Laws.Admitted_guest
     | Error
         ( Authz_slack_guest.Not_a_guest
         | Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t)
         | Authz_slack_guest.Owner_inactive (_ : person)
         | Authz_slack_guest.Owner_revocation_pending (_ : person) ) -> fallback)
;;

let account_fact_for trusted ~keeper ~team ~user : person Laws.account_fact =
  (match Slack_sender_access.account ~sender_team_id:(Some team) ~sender_user_id:user with
   | None -> Laws.No_grant
   | Some (team_id, slack_user_id) ->
     let guest_or = guest_or trusted ~keeper ~team_id ~slack_user_id in
     (match Authz_slack_link.owner trusted ~team_id ~slack_user_id with
      | Ok person ->
        let state = state_of trusted in
        (* A personal link can name the same person from multiple Slack
           accounts. Only the active registration can speak as the
           Keeper's owner, even after an unlink and a new personal link. *)
        (match Option.bind keeper (Authz_slack_link_state.registration state.slack_links) with
         | Some (_, registration) when Authz_types.User_id.equal registration.owner person ->
           if Authz_types.Slack_team_id.equal registration.team_id team_id
              && Authz_types.Slack_user_id.equal registration.slack_user_id slack_user_id
              && Option.is_some (Option.bind keeper (Authz_state.slack_owner state))
           then Laws.Linked (person, true)
           else guest_or (Laws.Linked (person, false))
         | Some _ | None -> guest_or (Laws.Linked (person, true)))
      | Error
          ( Authz_slack_link.Link_revocation_pending person
          | Authz_slack_link.Principal_inactive person
          | Authz_slack_link.Principal_revocation_pending person ) -> Laws.Linked (person, false)
      | Error Authz_slack_link.Not_linked -> guest_or Laws.No_grant))
;;

let account_fact facts ~team ~user : person Laws.account_fact =
  match facts with
  | Accounts_off | Unread | Uncertain _ -> Laws.Not_read
  | Snapshot { installed; _ } when not (Lazy.force installed) -> Laws.Not_read
  | Snapshot { trusted; keeper; _ } ->
    account_fact_for trusted ~keeper ~team ~user
;;

let manages state ~keeper person =
  Keeper_access.check ~state ~caller:(Keeper_access.Slack_linked_person person)
    ~scope:Keeper_access_scope.Private_mutate ~keeper
;;

(* Who may order the Keeper is read from the records, not from who opened the
   turn. Records that could not be read name no manager, so the words keep
   their standing. The console is the operator of an installation without
   accounts; with accounts on, its old text names no person to look up. *)
let managers facts : person Laws.managers =
  match facts with
  | Accounts_off ->
    { Laws.person_manages = (fun (_ : person) -> false); console_manages = true }
  | Snapshot { trusted; keeper = Some engine; installed = (_ : bool Lazy.t) } ->
    { Laws.person_manages =
        manages (state_of trusted) ~keeper:(Authz_types.Engine_name.to_string engine)
    ; console_manages = false
    }
  | Snapshot { keeper = None; _ } | Unread | Uncertain _ ->
    { Laws.person_manages = (fun (_ : person) -> false); console_manages = false }
;;

type writer =
  | Principal
  | Manager
  | Standing of Laws.standing

let writer facts principal identity =
  let same_person = Authz_types.User_id.equal in
  let fact team user = account_fact facts ~team ~user in
  match Laws.standing_of same_person (managers facts) fact principal identity with
  | Some standing -> Standing standing
  | None -> if Laws.same_as same_person fact principal identity then Principal else Manager
;;

let uncertain = function
  | Uncertain (_ : Authz_zone.uncertain) -> true
  | Accounts_off | Unread | Snapshot _ -> false
;;

let observation_current facts ~keeper route =
  match facts with
  | Accounts_off | Unread | Uncertain _ -> false
  | Snapshot { trusted; _ } -> Slack_sender_access.observation_current trusted ~keeper route
;;

let owner_delivery facts (route : Keeper_continuation_channel.t) =
  match facts, route with
  | Snapshot { trusted; keeper = Some engine; _ },
    Slack { registration = Some reference; sender_team_id; user_id; team_id;
            direct_messages_team_id; _ } ->
    let state = state_of trusted in
    (match Authz_slack_link_state.owner_at_registration state.slack_links engine ~reference with
     | None -> false
     | Some account ->
       String.equal user_id (Authz_types.Slack_user_id.to_string account.slack_user_id)
       && Slack_sender_access.same_workspace
            ~workspace:(Authz_types.Slack_team_id.to_string account.team_id)
            ~sender_team_id ~direct_messages_team_id ~team_id
       && manages state ~keeper:(Authz_types.Engine_name.to_string engine) account.owner)
  | (Accounts_off | Unread | Uncertain _ | Snapshot { keeper = None; _ }), Slack _
  | Snapshot { keeper = Some _; _ }, Slack { registration = None; _ }
  | _, (Dashboard _ | Telegram _ | Imessage _ | Gate _ | Discord _ | Keeper _ | Unrouted _) ->
    false
;;

let slack_admission facts ~keeper route =
  match facts with
  | Accounts_off | Unread -> Slack_sender_access.No_access_environment
  | Uncertain why -> Slack_sender_access.Zone_uncertain why
  | Snapshot { trusted; _ } -> Slack_sender_access.judge_saved_route trusted ~keeper route
;;

let linked_sender facts ~sender_team_id ~sender_user_id =
  match facts, Slack_sender_access.account ~sender_team_id ~sender_user_id with
  | Snapshot { trusted; _ }, Some (team_id, slack_user_id) ->
    Result.to_option (Authz_slack_link.owner trusted ~team_id ~slack_user_id)
  | (Accounts_off | Unread | Uncertain _), _ | Snapshot _, None -> None
;;

let handed facts record =
  let known team user =
    match facts with
    | Accounts_off | Unread | Uncertain _ -> Laws.Not_read
    | Snapshot { trusted; keeper; installed = (_ : bool Lazy.t) } ->
      account_fact_for trusted ~keeper ~team ~user
  in
  Laws.handed_record known record
;;

type slack_review_authority =
  | Slack_owner of string
  | Not_slack_owner
  | Slack_app_verifying
  | Authority_unavailable

let registered_owner facts ~keeper =
  match facts with
  | Snapshot { trusted; keeper = Some engine; installed }
    when String.equal keeper (Authz_types.Engine_name.to_string engine) && Lazy.force installed ->
    let state = state_of trusted in
    (match Authz_state.slack_owner state engine with
     | Some (binding, owner) when manages state ~keeper owner.owner ->
       Some (Authz_record.Hash.to_hex binding.owner_link, owner.owner)
     | Some _ | None -> None)
  | Snapshot _ | Accounts_off | Unread | Uncertain _ -> None
;;

let slack_owner_registration facts ~keeper =
  Option.map fst (registered_owner facts ~keeper)
;;

let slack_review_authority facts ~keeper reviewer =
  match facts with
  | Accounts_off | Unread -> Not_slack_owner
  | Uncertain _ -> Authority_unavailable
  | Snapshot _ ->
    match registered_owner facts ~keeper with
    | None ->
      (match Slack_apps.bot_token_for ~keeper_name:keeper with
       | Error (Slack_app.App_unreachable Slack_app.App_verifying) -> Slack_app_verifying
       | Ok _ | Error (Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _
                     | Slack_app.App_unreachable (No_app_file | App_not_started _ | App_closed _)) ->
         Not_slack_owner)
    | Some (registration, person) ->
      (* This is the registered owner's decision even if the owner wrote in
         the session. Never substitute the owner for the turn principal. *)
      let fact team user = account_fact facts ~team ~user in
      if Laws.same_as Authz_types.User_id.equal fact (Laws.Person person) reviewer
      then Slack_owner registration
      else Not_slack_owner
;;

type review_authority = Keeper_manager | Registered_slack_owner

let review_status facts ~keeper ~authority ~record reviewer =
  match authority, facts with
  | Registered_slack_owner, _ ->
    (match slack_review_authority facts ~keeper reviewer with
     | Slack_owner _ -> Laws.Authorized
     | Not_slack_owner -> Laws.Unauthorized
     | Slack_app_verifying -> Laws.Verification_pending Slack_verification
     | Authority_unavailable -> Laws.Verification_pending Authority_snapshot)
  | Keeper_manager, Uncertain _ -> Laws.Verification_pending Authority_snapshot
  | Keeper_manager, (Accounts_off | Unread | Snapshot _) ->
    let fact team user = account_fact facts ~team ~user in
    if Laws.answer_accepted (managers facts) fact record reviewer
    then Laws.Authorized
    else Laws.Unauthorized
;;

let writer_label = function
  | Principal -> "principal"
  | Manager -> "manager"
  | Standing standing -> Outside_text_vocabulary.standing standing
;;

let identity_kind = Outside_text_identity.kind
let identity_to_json = Outside_text_identity.to_json
let identity_of_json = Outside_text_identity.of_json
