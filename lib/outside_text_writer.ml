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
  | Uncertain of Authz_zone.uncertain
  | Snapshot of
      { trusted : Authz_zone.trusted
      ; keeper : Authz_types.Engine_name.t option
      ; installed : bool Lazy.t
      }

let state_of (trusted : Authz_zone.trusted) = (trusted :> Authz_zone.snapshot).Authz_zone.state

let read_facts environment ~keeper =
  match environment with
  | Runtime_account_access.No_keeper_access | Runtime_account_access.Test_operator_access -> Unread
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error why -> Uncertain why
     | Ok trusted ->
       (match (state_of trusted).Authz_state.mode with
        | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
          Unread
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
  | Unread | Uncertain _ -> Laws.Not_read
  | Snapshot { installed; _ } when not (Lazy.force installed) -> Laws.Not_read
  | Snapshot { trusted; keeper; _ } ->
    account_fact_for trusted ~keeper ~team ~user
;;

let manages state ~keeper person =
  Keeper_access.check ~state ~caller:(Keeper_access.Slack_linked_person person)
    ~scope:Keeper_access_scope.Private_mutate ~keeper
;;

(* The person who may order the Keeper is read from the records, not from who
   opened the turn. Records that could not be read name no manager, so the
   words keep their standing. *)
let manages_keeper facts person =
  match facts with
  | Snapshot { trusted; keeper = Some engine; installed = (_ : bool Lazy.t) } ->
    manages (state_of trusted) ~keeper:(Authz_types.Engine_name.to_string engine) person
  | Snapshot { keeper = None; _ } | Unread | Uncertain _ -> false
;;

type writer =
  | Principal
  | Manager
  | Standing of Laws.standing

let writer facts principal identity =
  let same_person = Authz_types.User_id.equal in
  let fact team user = account_fact facts ~team ~user in
  match Laws.standing_of same_person (manages_keeper facts) fact principal identity with
  | Some standing -> Standing standing
  | None -> if Laws.same_as same_person fact principal identity then Principal else Manager
;;

let observation_current facts ~keeper route =
  match facts with
  | Unread | Uncertain _ -> false
  | Snapshot { trusted; _ } -> Slack_sender_access.observation_current trusted ~keeper route
;;

let slack_admission facts ~keeper route =
  match facts with
  | Unread -> Slack_sender_access.No_access_environment
  | Uncertain why -> Slack_sender_access.Zone_uncertain why
  | Snapshot { trusted; _ } -> Slack_sender_access.judge_saved_route trusted ~keeper route
;;

let linked_sender facts ~sender_team_id ~sender_user_id =
  match facts, Slack_sender_access.account ~sender_team_id ~sender_user_id with
  | Snapshot { trusted; _ }, Some (team_id, slack_user_id) ->
    Result.to_option (Authz_slack_link.owner trusted ~team_id ~slack_user_id)
  | (Unread | Uncertain _), _ | Snapshot _, None -> None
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
  | Snapshot _ | Unread | Uncertain _ -> None
;;

let slack_owner_registration facts ~keeper =
  Option.map fst (registered_owner facts ~keeper)
;;

let slack_review_authority facts ~keeper reviewer =
  match facts with
  | Unread -> Not_slack_owner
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

let review_status facts ~keeper ~authority ~principal ~record reviewer =
  match authority, facts with
  | Registered_slack_owner, _ ->
    (match slack_review_authority facts ~keeper reviewer with
     | Slack_owner _ -> Laws.Authorized
     | Not_slack_owner -> Laws.Unauthorized
     | Slack_app_verifying -> Laws.Verification_pending Slack_verification
     | Authority_unavailable -> Laws.Verification_pending Authority_snapshot)
  | Keeper_manager, Uncertain _ -> Laws.Verification_pending Authority_snapshot
  | Keeper_manager, Unread -> Laws.Unauthorized
  | Keeper_manager, Snapshot { trusted; _ } ->
    let state = state_of trusted in
    let manages = manages state ~keeper in
    let linked_users person =
      Some
        (Authz_state.slack_links_of state person
         |> List.map (fun (_, (link : Authz_slack_link_state.link)) ->
           Authz_types.Slack_user_id.to_string link.slack_user_id))
    in
    let person =
      match reviewer with
      | Laws.Masc_person person -> Some person
      | Laws.Slack_account (Some team, user) ->
        (match account_fact facts ~team ~user with
         | Laws.Linked (person, true) -> Some person
         | Laws.Linked (_, false) | Laws.Admitted_guest | Laws.No_grant | Laws.Not_read -> None)
      | Laws.Slack_account (None, _) | Laws.Discord_account _ | Laws.Operator_console
      | Laws.Bot_app _ | Laws.Web_domain _ | Laws.Addon_output _ | Laws.Workspace
      | Laws.Unknown_writer -> None
    in
    (* Comparing an authenticated manager to old Slack authors needs their
       personal links even without an open bot. *)
    let authorship team user = account_fact_for trusted ~keeper:None ~team ~user in
    match person with
    | Some person when manages person ->
      if Laws.answer_accepted Authz_types.User_id.equal String.equal manages authorship linked_users
           principal record reviewer
      then Laws.Authorized
      else Laws.Unauthorized
    | None | Some _ -> Laws.Unauthorized
;;

let writer_label = function
  | Principal -> "principal"
  | Manager -> "manager"
  | Standing standing -> Outside_text_vocabulary.standing standing
;;

let identity_kind : identity -> string = function
  | Laws.Slack_account _ -> "slack_account"
  | Laws.Discord_account _ -> "discord_account"
  | Laws.Masc_person _ -> "masc_person"
  | Laws.Operator_console -> "operator_console"
  | Laws.Bot_app _ -> "bot_app"
  | Laws.Web_domain _ -> "web_domain"
  | Laws.Addon_output _ -> "addon_output"
  | Laws.Workspace -> "workspace"
  | Laws.Unknown_writer -> "unknown"
;;

let identity_to_json (identity : identity) : Yojson.Safe.t =
  let fields : (string * Yojson.Safe.t) list =
    match identity with
    | Laws.Slack_account (team, user) ->
      let team = match team with Some team -> `String team | None -> `Null in
      [ "team", team; "user", `String user ]
    | Laws.Discord_account user -> [ "user", `String user ]
    | Laws.Masc_person person ->
      [ "person", `String (Authz_types.User_id.to_string person) ]
    | Laws.Bot_app app -> [ "app", `String app ]
    | Laws.Web_domain domain -> [ "domain", `String domain ]
    | Laws.Addon_output (package, output) ->
      [ "package", `String package; "output", `String output ]
    | Laws.Operator_console | Laws.Workspace | Laws.Unknown_writer -> []
  in
  `Assoc (("kind", `String (identity_kind identity)) :: fields)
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
