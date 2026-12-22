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
  | Links_not_in_force
  | Zone_uncertain of Authz_zone.uncertain
  | No_access_environment

let guest_refusal_code = function
  | Authz_slack_guest.Not_a_guest -> "not_a_guest"
  | Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t) ->
    "person_grant_revocation_pending"
  | Authz_slack_guest.Channel_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t) ->
    "channel_grant_revocation_pending"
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
    Links_not_in_force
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
               Keeper_access.check
                 ~state
                 ~caller:(Keeper_access.Slack_linked_person person)
                 ~scope:Keeper_access_scope.Private_mutate
                 ~keeper
             then Linked_and_allowed person
             else Linked_not_allowed (Keeper_refuses person))))
;;

type place =
  | Direct_message
  | Channel of
      { team_id : string option
      ; channel_id : string
      }

(* The channel a grant of a channel would name. A direct message, a
   workspace that is [None] and ids outside Slack's alphabet name none. *)
let granted_channel = function
  | Direct_message -> None
  | Channel { team_id = None; channel_id = _ } -> None
  | Channel { team_id = Some team; channel_id } ->
    (match
       Authz_types.Slack_team_id.of_string team, Authz_types.Slack_channel_id.of_string channel_id
     with
     | Ok channel_team_id, Ok channel_id -> Some { Authz_slack_guest.channel_team_id; channel_id }
     | Ok (_ : Authz_types.Slack_team_id.t), Error (_ : Authz_id.error)
     | Error (_ : Authz_id.error), (Ok (_ : Authz_types.Slack_channel_id.t) | Error (_ : Authz_id.error))
       -> None)
;;

(* The guest grants, read on the snapshot the link was judged on. A Keeper
   name or an account a grant cannot hold is no guest. *)
let judge_guest trusted ~linked ~keeper ~sender_team_id ~sender_user_id ~place =
  match Authz_types.Engine_name.of_string keeper, account ~sender_team_id ~sender_user_id with
  | Error (_ : Authz_id.error), (Some (_ : Authz_types.Slack_team_id.t * Authz_types.Slack_user_id.t) | None)
  | Ok (_ : Authz_types.Engine_name.t), None ->
    Guest_refused { linked; refusal = Authz_slack_guest.Not_a_guest }
  | Ok engine_name, Some (team_id, slack_user_id) ->
    (match
       Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id
         ~channel:(granted_channel place)
     with
     | Ok grant -> Guest { grant; linked }
     | Error refusal -> Guest_refused { linked; refusal })
;;

(* Only an account no link names and a linked person the Keeper refuses
   fall through to the guest grants. A held unlink, a person who is
   disabled or whose revocation is held, and a person without the turn
   permission stay refused, so a grant of a channel does not undo them. *)
let judge trusted ~keeper ~sender_team_id ~sender_user_id ~place =
  let guest ~linked = judge_guest trusted ~linked ~keeper ~sender_team_id ~sender_user_id ~place in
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
    | Links_not_in_force
    | Zone_uncertain (_ : Authz_zone.uncertain)
    | No_access_environment ) as decided -> decided
;;

let decide environment ~keeper ~sender_team_id ~sender_user_id ~place =
  match environment with
  | Runtime_account_access.No_keeper_access -> No_access_environment
  | Runtime_account_access.Test_operator_access -> Links_not_in_force
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Zone_uncertain uncertain
     | Ok trusted -> judge trusted ~keeper ~sender_team_id ~sender_user_id ~place)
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
    | Not_linked | Links_not_in_force | No_access_environment | Zone_uncertain _) -> false
;;

type givers =
  | No_one_grants
  | Granters of Authz_types.Slack_user_id.t list

(* Each person who may grant the Keeper's guests, by each Slack account a
   live link that is not held lets act as them in [team]: the accounts a
   mention there names. *)
let guest_code_givers environment ~keeper ~team_id =
  let ( let* ) = Option.bind in
  let read =
    let* zone =
      match environment with
      | Runtime_account_access.Multi_account_zone zone -> Some zone
      | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
    in
    let* trusted = Result.to_option (Authz_zone.read zone) in
    Some
      (match Authz_types.Engine_name.of_string keeper with
       | Ok engine_name -> (trusted, Authz_slack_guest.granters trusted ~engine_name)
       | Error (_ : Authz_id.error) -> (trusted, []))
  in
  match read with
  | None -> Granters []
  | Some ((_ : Authz_zone.trusted), []) -> No_one_grants
  | Some (trusted, people) ->
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    let accounts team person =
      List.filter_map
        (fun ((_ : Authz_types.Slack_link_id.t), (link : Authz_slack_link_state.link)) ->
          let acts_as_person =
            match
              Authz_slack_link.owner
                trusted
                ~team_id:link.Authz_slack_link_state.team_id
                ~slack_user_id:link.Authz_slack_link_state.slack_user_id
            with
            | Ok owner -> Authz_types.User_id.equal owner person
            | Error (_ : Authz_slack_link.owner_refusal) -> false
          in
          if Authz_types.Slack_team_id.equal link.Authz_slack_link_state.team_id team && acts_as_person
          then Some link.Authz_slack_link_state.slack_user_id
          else None)
        (Authz_state.slack_links_of state person)
    in
    (match Option.map Authz_types.Slack_team_id.of_string team_id with
     | Some (Ok team) -> Granters (List.concat_map (accounts team) people)
     | Some (Error (_ : Authz_id.error)) | None -> Granters [])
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
    { decision = Links_not_in_force; operator_keeper = true }
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> { decision = Zone_uncertain uncertain; operator_keeper = false }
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
