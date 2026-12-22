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
  | No_environment
  | Links_off
  | Uncertain of Authz_zone.uncertain
  | Snapshot of
      { trusted : Authz_zone.trusted
      ; keeper : Authz_types.Engine_name.t option
      ; channel : Authz_slack_guest.channel option
      }

let state_of (trusted : Authz_zone.trusted) = (trusted :> Authz_zone.snapshot).Authz_zone.state

let read_facts environment ~keeper ~place =
  match environment with
  | Runtime_account_access.No_keeper_access -> No_environment
  | Runtime_account_access.Test_operator_access -> Links_off
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Uncertain uncertain
     | Ok trusted ->
       (match (state_of trusted).Authz_state.mode with
        | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
          Links_off
        | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) ->
          (* A Keeper name no grant can hold has no guests. *)
          Snapshot
            { trusted
            ; keeper = Result.to_option (Authz_types.Engine_name.of_string keeper)
            ; channel = Slack_sender_access.granted_channel place
            }))
;;

let slack_admission facts ~keeper ~sender_team_id ~sender_user_id ~place =
  match facts with
  | No_environment -> Slack_sender_access.No_access_environment
  | Links_off -> Slack_sender_access.Links_not_in_force
  | Uncertain cause -> Slack_sender_access.Zone_uncertain cause
  | Snapshot { trusted; _ } ->
    Slack_sender_access.judge trusted ~keeper ~sender_team_id ~sender_user_id ~place
;;

let at_place facts ~place =
  match facts with
  | (No_environment | Links_off | Uncertain _) as absent -> absent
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
  | No_environment | Links_off | Uncertain _ -> Laws.Not_read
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

let may_review facts ~keeper ~principal ~record reviewer =
  match facts with
  | Uncertain reason -> Error reason
  | No_environment | Links_off -> Ok false
  | Snapshot { trusted; _ } ->
    let state = state_of trusted in
    let fact team user = account_fact facts ~team ~user in
    let manages person =
      Keeper_access.check ~state ~caller:(Keeper_access.Slack_linked_person person)
        ~scope:Keeper_access_scope.Private_mutate ~keeper
    in
    let linked_users person =
      Some
        (Authz_state.slack_links_of state person
         |> List.map (fun (_, (link : Authz_slack_link_state.link)) ->
           Authz_types.Slack_user_id.to_string link.slack_user_id))
    in
    let manager =
      match reviewer with
      | Laws.Masc_person person -> manages person
      | Laws.Slack_account (Some team, user) ->
        (match fact team user with
         | Laws.Linked (person, true) -> manages person
         | Laws.Linked (_, false) | Laws.Admitted_guest | Laws.No_grant | Laws.Not_read -> false)
      | Laws.Slack_account (None, _) | Laws.Discord_account _ | Laws.Operator_console
      | Laws.Bot_app _ | Laws.Web_domain _ | Laws.Addon_output _ | Laws.Workspace
      | Laws.Unknown_writer -> false
    in
    Ok (manager
        && Laws.answer_accepted Authz_types.User_id.equal String.equal manages fact linked_users
             principal record reviewer)
;;

let writer_label = function
  | Principal -> "principal"
  | Standing standing -> Outside_text_vocabulary.standing standing
;;

let identity_to_json : identity -> Yojson.Safe.t = function
  | Laws.Slack_account (team, user) ->
    let team = match team with Some team -> `String team | None -> `Null in
    `Assoc [ "kind", `String "slack_account"; "team", team; "user", `String user ]
  | Laws.Discord_account user ->
    `Assoc [ "kind", `String "discord_account"; "user", `String user ]
  | Laws.Masc_person person ->
    `Assoc
      [ "kind", `String "masc_person"
      ; "person", `String (Authz_types.User_id.to_string person)
      ]
  | Laws.Operator_console -> `Assoc [ "kind", `String "operator_console" ]
  | Laws.Bot_app app -> `Assoc [ "kind", `String "bot_app"; "app", `String app ]
  | Laws.Web_domain domain -> `Assoc [ "kind", `String "web_domain"; "domain", `String domain ]
  | Laws.Addon_output (package, output) ->
    `Assoc
      [ "kind", `String "addon_output"; "package", `String package; "output", `String output ]
  | Laws.Workspace -> `Assoc [ "kind", `String "workspace" ]
  | Laws.Unknown_writer -> `Assoc [ "kind", `String "unknown" ]
;;

let identity_of_json (json : Yojson.Safe.t) : (identity, string) result =
  let ( let* ) = Result.bind in
  match json with
  | `Assoc fields ->
    let text name =
      match List.assoc_opt name fields with
      | Some (`String value) -> Ok value
      | Some
          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null )
      | None ->
        Error (Printf.sprintf "writer identity needs a string %s" name)
    in
    let* kind = text "kind" in
    (match kind with
     | "slack_account" ->
       let* user = text "user" in
       (match List.assoc_opt "team" fields with
        | Some (`String team) -> Ok (Laws.Slack_account (Some team, user))
        | Some `Null -> Ok (Laws.Slack_account (None, user))
        | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) | None ->
          Error "writer identity needs a team, a string or null")
     | "discord_account" ->
       let* user = text "user" in
       Ok (Laws.Discord_account user)
     | "masc_person" ->
       let* person = text "person" in
       (match Authz_types.User_id.of_string person with
        | Ok person -> Ok (Laws.Masc_person person)
        | Error error -> Error ("writer identity person: " ^ Authz_id.error_to_string error))
     | "operator_console" -> Ok Laws.Operator_console
     | "bot_app" ->
       let* app = text "app" in
       Ok (Laws.Bot_app app)
     | "web_domain" ->
       let* domain = text "domain" in
       Ok (Laws.Web_domain domain)
     | "addon_output" ->
       let* package = text "package" in
       let* output = text "output" in
       Ok (Laws.Addon_output (package, output))
     | "workspace" -> Ok Laws.Workspace
     | "unknown" -> Ok Laws.Unknown_writer
     | other -> Error ("unknown writer identity kind: " ^ other))
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "writer identity must be an object"
;;
