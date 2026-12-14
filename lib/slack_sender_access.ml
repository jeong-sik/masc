(* See the interface. *)

type refusal =
  | Link_revocation_pending
  | Principal_inactive of Authz_types.User_id.t
  | Principal_revocation_pending of Authz_types.User_id.t
  | Keeper_refuses of Authz_types.User_id.t

type decision =
  | Linked_and_allowed of Authz_types.User_id.t
  | Not_linked
  | Linked_not_allowed of refusal
  | Links_not_in_force
  | Zone_uncertain of Authz_zone.uncertain
  | No_access_environment

let decision_code = function
  | Linked_and_allowed (_ : Authz_types.User_id.t) -> "linked_and_allowed"
  | Not_linked -> "not_linked"
  | Linked_not_allowed Link_revocation_pending -> "link_revocation_pending"
  | Linked_not_allowed (Principal_inactive (_ : Authz_types.User_id.t)) -> "principal_inactive"
  | Linked_not_allowed (Principal_revocation_pending (_ : Authz_types.User_id.t)) ->
    "principal_revocation_pending"
  | Linked_not_allowed (Keeper_refuses (_ : Authz_types.User_id.t)) -> "keeper_refuses"
  | Links_not_in_force -> "links_not_in_force"
  | Zone_uncertain (_ : Authz_zone.uncertain) -> "zone_uncertain"
  | No_access_environment -> "no_access_environment"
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

let judge (trusted : Authz_zone.trusted) ~keeper ~sender_team_id ~sender_user_id =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match state.Authz_state.mode with
  | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
    Links_not_in_force
  | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) ->
    (match account ~sender_team_id ~sender_user_id with
     | None -> Not_linked
     | Some (team_id, slack_user_id) ->
       (match Authz_slack_link.owner trusted ~team_id ~slack_user_id with
        | Error Authz_slack_link.Not_linked -> Not_linked
        | Error Authz_slack_link.Link_revocation_pending ->
          Linked_not_allowed Link_revocation_pending
        | Error (Authz_slack_link.Principal_inactive person) ->
          Linked_not_allowed (Principal_inactive person)
        | Error (Authz_slack_link.Principal_revocation_pending person) ->
          Linked_not_allowed (Principal_revocation_pending person)
        | Ok person ->
          if
            Keeper_access.check
              ~state
              ~caller:(Keeper_access.Slack_linked_person person)
              ~scope:Keeper_access_scope.Private_mutate
              ~keeper
          then Linked_and_allowed person
          else Linked_not_allowed (Keeper_refuses person)))
;;

let decide environment ~keeper ~sender_team_id ~sender_user_id =
  match environment with
  | Runtime_account_access.No_keeper_access -> No_access_environment
  | Runtime_account_access.Test_operator_access -> Links_not_in_force
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Zone_uncertain uncertain
     | Ok trusted -> judge trusted ~keeper ~sender_team_id ~sender_user_id)
;;
