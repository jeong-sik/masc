(* See the interface. *)

type refusal =
  | Link_revocation_pending
  | Principal_inactive of Authz_types.User_id.t
  | Principal_revocation_pending of Authz_types.User_id.t
  | Lacks_turn_permission of
      { person : Authz_types.User_id.t
      ; reason : Auth_gate.reason
      }
  | Keeper_refuses of Authz_types.User_id.t

type decision =
  | Linked_and_allowed of Authz_types.User_id.t
  | Guest of
      { grant : Authz_types.Slack_guest_grant_id.t
      ; linked : bool
      }
  | Not_linked
  | Linked_not_allowed of refusal
  | Guest_refused of
      { linked : bool
      ; refusal : Authz_slack_guest.refusal
      }
  | Test_operator
  | Zone_uncertain of Authz_zone.uncertain
  | No_access_environment
  | Wrong_installation

let role = function
  | Linked_and_allowed _ | Test_operator -> Connector_laws.Owner
  | Guest _ -> Connector_laws.Code_guest
  | Not_linked | Linked_not_allowed _ | Guest_refused _
  | Zone_uncertain _ | No_access_environment | Wrong_installation -> Connector_laws.Outside
;;

let guest_refusal_code = function
  | Authz_slack_guest.Not_a_guest -> "not_a_guest"
  | Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t) ->
    "person_grant_revocation_pending"
  | Authz_slack_guest.Owner_inactive (_ : Authz_types.User_id.t) -> "owner_inactive"
  | Authz_slack_guest.Owner_revocation_pending (_ : Authz_types.User_id.t) ->
    "owner_revocation_pending"
;;

let decision_code = function
  | Linked_and_allowed (_ : Authz_types.User_id.t) -> "linked_and_allowed"
  | Guest { grant = _; linked = true } -> "linked_guest"
  | Guest { grant = _; linked = false } -> "guest"
  | Not_linked -> "not_linked"
  | Guest_refused { linked = true; refusal } -> "linked_guest_refused_" ^ guest_refusal_code refusal
  | Guest_refused { linked = false; refusal } -> "guest_refused_" ^ guest_refusal_code refusal
  | Linked_not_allowed Link_revocation_pending -> "link_revocation_pending"
  | Linked_not_allowed (Principal_inactive (_ : Authz_types.User_id.t)) -> "principal_inactive"
  | Linked_not_allowed (Principal_revocation_pending (_ : Authz_types.User_id.t)) ->
    "principal_revocation_pending"
  | Linked_not_allowed (Lacks_turn_permission { person = _; reason = _ }) -> "lacks_turn_permission"
  | Linked_not_allowed (Keeper_refuses (_ : Authz_types.User_id.t)) -> "keeper_refuses"
  | Test_operator -> "test_operator"
  | Zone_uncertain (_ : Authz_zone.uncertain) -> "zone_uncertain"
  | No_access_environment -> "no_access_environment"
  | Wrong_installation -> "wrong_installation"
;;

(* The account a link would hold. An event that names no workspace, or ids
   outside Slack's alphabet, names no account a link could hold. *)
let account ~sender_team_id ~sender_user_id =
  match sender_team_id with
  | None -> None
  | Some team ->
    (match
       Authz_types.Slack_team_id.of_string team, Authz_types.Slack_user_id.of_string sender_user_id
     with
     | Ok team_id, Ok slack_user_id -> Some (team_id, slack_user_id)
     | Ok (_ : Authz_types.Slack_team_id.t), Error (_ : Authz_id.error)
     | Error (_ : Authz_id.error), (Ok (_ : Authz_types.Slack_user_id.t) | Error (_ : Authz_id.error))
       -> None)
;;

(* The dashboard's turn route asks this before the Keeper ([Auth_gate.decide]
   on its [Tool_actor] access), and so does a Slack app: one catalog entry
   names the permission for both. *)
let holds_turn_permission state person =
  let principal = Authz_types.Principal.Human person in
  Result.bind
    (Auth_gate.tool_permission Keeper_access.turn_tool_name)
    (Auth_gate.permits
       ~role:(Auth_gate.role_of state principal)
       ~narrowing:(Auth.narrowing_of_principal state principal)
       ~pat_binding:Authz_types.Pat_binding.Not_pat)
;;

let judge_link (trusted : Authz_zone.trusted) ~keeper ~sender_team_id ~sender_user_id =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match state.Authz_state.mode with
  | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
    No_access_environment
  | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) ->
    (match account ~sender_team_id ~sender_user_id with
     | None -> Not_linked
     | Some (team_id, slack_user_id) ->
       (match Authz_slack_link.owner trusted ~team_id ~slack_user_id with
        | Error Authz_slack_link.Not_linked -> Not_linked
        | Error (Authz_slack_link.Link_revocation_pending (_ : Authz_types.User_id.t)) ->
          Linked_not_allowed Link_revocation_pending
        | Error (Authz_slack_link.Principal_inactive person) ->
          Linked_not_allowed (Principal_inactive person)
        | Error (Authz_slack_link.Principal_revocation_pending person) ->
          Linked_not_allowed (Principal_revocation_pending person)
        | Ok person ->
          (match holds_turn_permission state person with
           | Error reason -> Linked_not_allowed (Lacks_turn_permission { person; reason })
           | Ok () ->
             if
               (match Authz_types.Engine_name.of_string keeper with
                | Error _ -> false
                | Ok engine ->
                  match Authz_state.slack_owner state engine with
                  | None -> false
                  | Some (_, owner) ->
                    Authz_types.User_id.equal person owner.owner
                    && Authz_types.Slack_team_id.equal team_id owner.team_id
                    && Authz_types.Slack_user_id.equal slack_user_id owner.slack_user_id)
               && Keeper_access.check
                 ~state
                 ~caller:(Keeper_access.Slack_linked_person person)
                 ~scope:Keeper_access_scope.Private_mutate
                 ~keeper
             then Linked_and_allowed person
             else Linked_not_allowed (Keeper_refuses person))))
;;

type place =
  | Direct_message of string option
  | Channel of
      { team_id : string option
      ; channel_id : string
      }

(* A token rotation leaves the App ID and workspace unchanged. Do not
   substitute a fresh installation for the one the owner authorized. Keep
   checking the reservation during an unlink, before inspecting any code. *)
let installed_workspace (trusted : Authz_zone.trusted) ~keeper =
  let ( let* ) = Option.bind in
  let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
  let* bot, _ = Slack_apps.open_keeper_bot ~keeper_name:keeper in
  let state = (trusted :> Authz_zone.snapshot).state in
  match Authz_slack_link_state.registration state.slack_links engine with
  | None -> Some bot.team_id
  | Some registered ->
    if Authz_slack_link_state.matches_installation registered
         ~app_id:bot.bot_app_id ~team_id:bot.team_id
    then Some bot.team_id else None
;;

let receiving_workspace trusted ~keeper ~place =
  let workspace = match place with Direct_message team_id | Channel { team_id; _ } -> team_id in
  match workspace, installed_workspace trusted ~keeper with
  | Some received, Some installed -> String.equal received installed
  | None, _ | Some _, None -> false
;;

(* Guest admission always uses the same trusted snapshot as owner admission. *)
let judge_guest trusted ~linked ~keeper ~sender_team_id ~sender_user_id =
  match Authz_types.Engine_name.of_string keeper, account ~sender_team_id ~sender_user_id with
  | Error (_ : Authz_id.error), (Some (_ : Authz_types.Slack_team_id.t * Authz_types.Slack_user_id.t) | None)
  | Ok (_ : Authz_types.Engine_name.t), None ->
    Guest_refused { linked; refusal = Authz_slack_guest.Not_a_guest }
  | Ok engine_name, Some (team_id, slack_user_id) ->
    (match
       Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id
     with
     | Ok grant -> Guest { grant; linked }
     | Error refusal -> Guest_refused { linked; refusal })
;;

(* Only an account no link names and a linked person the Keeper refuses
   fall through to the guest grants. A held unlink, a person who is
   disabled or whose revocation is held, and a person without the turn
   permission stay refused. *)
let judge trusted ~keeper ~sender_team_id ~sender_user_id =
  let guest ~linked = judge_guest trusted ~linked ~keeper ~sender_team_id ~sender_user_id in
  match judge_link trusted ~keeper ~sender_team_id ~sender_user_id with
  | Not_linked -> guest ~linked:false
  | Linked_not_allowed (Keeper_refuses (_ : Authz_types.User_id.t)) -> guest ~linked:true
  | ( Linked_and_allowed (_ : Authz_types.User_id.t)
    | Guest { grant = _; linked = _ }
    | Linked_not_allowed
        ( Link_revocation_pending
        | Principal_inactive (_ : Authz_types.User_id.t)
        | Principal_revocation_pending (_ : Authz_types.User_id.t)
        | Lacks_turn_permission { person = _; reason = _ } )
    | Guest_refused { linked = _; refusal = _ }
    | Test_operator
    | Zone_uncertain (_ : Authz_zone.uncertain)
    | No_access_environment
    | Wrong_installation ) as decided -> decided
;;

let decide environment ~keeper ~sender_team_id ~sender_user_id ~place =
  match environment with
  | Runtime_account_access.No_keeper_access -> No_access_environment
  | Runtime_account_access.Test_operator_access -> Test_operator
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Zone_uncertain uncertain
     | Ok trusted ->
       if receiving_workspace trusted ~keeper ~place
       then judge trusted ~keeper ~sender_team_id ~sender_user_id
       else Wrong_installation)
;;

(* The grant id is unique, including across revocation and re-invitation.
   A receipt is a comparison value only. Admission is always read afresh. *)
let invitation_receipt ~keeper grant =
  let data =
    Yojson.Safe.to_string
      (`List [ `String "masc.slack.invitation.v1"; `String keeper
             ; `String (Authz_types.Slack_guest_grant_id.to_string grant) ])
  in
  Agent_core_sha256.(digest_string data |> to_hex)
;;

let same_invitation ~keeper registration decision =
  match registration, decision with
  | None, _ -> true
  | Some expected, Guest { grant; _ } ->
    String.equal expected (invitation_receipt ~keeper grant)
  | Some _,
    (Linked_and_allowed _ | Linked_not_allowed _ | Guest_refused _
    | Not_linked | Test_operator | No_access_environment | Zone_uncertain _ | Wrong_installation) -> false
;;

type givers =
  | No_one_grants
  | Granters of Authz_types.Slack_user_id.t list

(* Mention only the account that actually registered this Keeper. *)
let guest_code_givers environment ~keeper ~team_id =
  let ( let* ) = Option.bind in
  let owner =
    let* zone =
      match environment with
      | Runtime_account_access.Multi_account_zone zone -> Some zone
      | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
    in
    let* trusted = Result.to_option (Authz_zone.read zone) in
    let* _ = installed_workspace trusted ~keeper in
    let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
    Authz_state.slack_owner (trusted :> Authz_zone.snapshot).state engine
  in
  match owner with
  | None -> No_one_grants
  | Some (_, link) ->
    (match team_id with
     | Some team when String.equal team (Authz_types.Slack_team_id.to_string link.team_id) ->
       Granters [ link.slack_user_id ]
     | Some _ | None -> Granters [])
;;

type presser =
  { decision : decision
  ; operator_keeper : bool
  }

(* [Keeper_access.check_in_process] for [Operator_keeper_turn], on the
   snapshot the decision read. A guest grant lets a person talk to the
   Keeper, never settle its tool approvals, so only the link is judged. *)
let decide_presser environment ~keeper ~sender_team_id ~sender_user_id =
  match environment with
  | Runtime_account_access.No_keeper_access ->
    { decision = No_access_environment; operator_keeper = false }
  | Runtime_account_access.Test_operator_access ->
    { decision = No_access_environment; operator_keeper = false }
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> { decision = Zone_uncertain uncertain; operator_keeper = false }
     | Ok trusted when Option.is_none (installed_workspace trusted ~keeper) ->
       { decision = Wrong_installation; operator_keeper = false }
     | Ok trusted ->
       { decision = judge_link trusted ~keeper ~sender_team_id ~sender_user_id
       ; operator_keeper =
           Keeper_access.check
             ~state:(trusted :> Authz_zone.snapshot).Authz_zone.state
             ~caller:Keeper_access.Operator_keeper_turn
             ~scope:Keeper_access_scope.Private_mutate
             ~keeper
       })
;;

let route_matches ~workspace ~direct_messages_team_id ~team_id =
  let here = String.equal workspace in
  match direct_messages_team_id, team_id with
  | None, None -> false
  | Some team, None | None, Some team -> here team
  | Some direct, Some team -> here direct && here team
;;

let same_workspace ~workspace ~sender_team_id ~direct_messages_team_id ~team_id =
  Option.equal String.equal sender_team_id (Some workspace)
  && route_matches ~workspace ~direct_messages_team_id ~team_id
;;

let may_post_guest_reply environment ~keeper ~app_workspace route =
  match (route : Keeper_continuation_channel.t), app_workspace with
  | Slack { user_id; sender_team_id; direct_messages_team_id; team_id; channel_id; registration; _ },
    Some workspace ->
    let place =
      match direct_messages_team_id with
      | Some _ -> Direct_message (Some workspace)
      | None -> Channel { team_id; channel_id }
    in
    let decision = decide environment ~keeper ~sender_team_id ~sender_user_id:user_id ~place in
    Connector_laws.permit_delivery (role decision)
      (route_matches ~workspace ~direct_messages_team_id ~team_id)
      (Isolated_answer (Option.is_some registration && same_invitation ~keeper registration decision))
  | Slack _, None
  | (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _), _ ->
    false
;;

let may_deliver purpose environment ~keeper ~app_workspace route =
  match (route : Keeper_continuation_channel.t) with
  | Slack { registration = Some _; _ } -> false
  | Slack { user_id; sender_team_id; direct_messages_team_id; team_id; registration = None; _ } ->
    let same_app =
      match app_workspace with
      | None -> false
      | Some workspace ->
        same_workspace ~workspace ~sender_team_id ~direct_messages_team_id ~team_id
    in
    let { decision; operator_keeper } =
      decide_presser environment ~keeper ~sender_team_id ~sender_user_id:user_id
    in
    let delivery =
      match purpose with
      | `Answer -> Connector_laws.Ordinary_answer
      | `Approval -> Approval_prompt (operator_keeper, Option.is_some direct_messages_team_id)
    in
    Connector_laws.permit_delivery (role decision) same_app delivery
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    false
;;

let may_post_approval = may_deliver `Approval
let may_post_reply = may_deliver `Answer

let may_reach_writer environment ~keeper ~app_workspace route =
  match (route : Keeper_continuation_channel.t) with
  | Slack { registration = Some _; _ } ->
    may_post_guest_reply environment ~keeper ~app_workspace route
  | Slack { registration = None; _ } ->
    may_post_reply environment ~keeper ~app_workspace route
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    false
;;

let may_post_notice = may_reach_writer

(* An observed channel message wakes the operator, never a person.
   Check the operator's ability to post without making the observation a
   direct request. Only the account in the current registration can qualify.
   The workspace of a Slack Connect author never comes from the envelope. *)
let may_post_observation environment ~keeper route =
  match environment, (route : Keeper_continuation_channel.t) with
  | Runtime_account_access.Multi_account_zone zone,
    Slack { team_id = Some received; direct_messages_team_id = None
          ; sender_team_id = None; user_id; _ } ->
    let ( let* ) = Option.bind in
    let allowed =
      let* trusted = Result.to_option (Authz_zone.read zone) in
      let* workspace = installed_workspace trusted ~keeper in
      let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
      let state = (trusted :> Authz_zone.snapshot).state in
      let* _, owner = Authz_state.slack_owner state engine in
      let team = Authz_types.Slack_team_id.to_string owner.team_id in
      let decision =
        judge_link trusted ~keeper ~sender_team_id:(Some team) ~sender_user_id:user_id
      in
      Some
        (String.equal workspace received && String.equal team workspace
         && Keeper_access.check ~state ~caller:Keeper_access.Operator_keeper_turn
              ~scope:Keeper_access_scope.Private_mutate ~keeper
         && Connector_laws.route_for (role decision) Observation = Owner_turn)
    in
    Option.value allowed ~default:false
  | (No_keeper_access | Test_operator_access), Slack _
  | Multi_account_zone _, Slack _
  | _, (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) -> false
;;

let may_act_from_turn environment ~keeper ~app_workspace route =
  match (route : Keeper_continuation_channel.t), app_workspace with
  | Slack { sender_team_id = None; team_id = Some received; _ }, Some workspace ->
    String.equal received workspace && may_post_observation environment ~keeper route
  | Slack _, (Some _ | None)
  | (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _), _ ->
    may_post_reply environment ~keeper ~app_workspace route
;;



let authorize check ~keeper ~token route () =
  Slack_apps.permits_delivery ~keeper_name:keeper ~token (fun ~app_workspace ->
    check (Runtime_account_access.keeper_access_environment ())
      ~keeper ~app_workspace:(Some app_workspace) route)
;;

let authorize_read = authorize may_reach_writer
let authorize_reply = authorize may_post_reply
let authorize_action = authorize may_act_from_turn
