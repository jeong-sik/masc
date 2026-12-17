(* See the interface. *)

module Gw = Slack_gateway_state
module Access = Slack_sender_access

type takes_guests = Takes_guests
type takes_no_guests = Takes_no_guests

type _ path =
  | Turn : takes_guests path
  | Ambient : takes_no_guests path
  | Home : takes_no_guests path

type _ verdict =
  | Admitted : _ verdict
  | Guest_admitted : Authz_types.Slack_guest_grant_id.t -> takes_guests verdict
  | Turned_away :
      { notice : string option
      ; receipt : (Gw.ingress_receipt, Gw.ingress_refusal) result
      }
      -> _ verdict

(* The values need no escape: a team id is letters and digits
   ({!Authz_types.Slack_team_id}), a code lowercase hex. *)
let link_page_url ~base_url ~sender_team_id ~code =
  match base_url with
  | None -> None
  | Some base ->
    let team =
      match Option.map Authz_types.Slack_team_id.of_string sender_team_id with
      | Some (Ok team) -> [ "team=" ^ Authz_types.Slack_team_id.to_string team ]
      | Some (Error (_ : Authz_id.error)) | None -> []
    in
    let code =
      match code with
      | Some code -> [ "code=" ^ code ]
      | None -> []
    in
    let query =
      match team @ code with
      | [] -> ""
      | pairs -> "?" ^ String.concat "&" pairs
    in
    Some (base ^ Slack_link_routes.page_path ^ query)
;;

type issue_link_code =
  team_id:Authz_types.Slack_team_id.t -> slack_user_id:Authz_types.Slack_user_id.t -> string

(* An account that no live link names is the one a code can help. *)
let asks_for_a_link = function
  | Access.Not_linked | Access.Guest_refused { linked = false; refusal = _ } -> true
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Links_not_in_force
  | Access.Guest { grant = _; linked = _ }
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Guest_refused { linked = true; refusal = _ }
  | Access.Zone_uncertain (_ : Authz_zone.uncertain)
  | Access.No_access_environment -> false
;;

(* Only the turn path tells its writer anything, so only it spends a code. *)
let link_code
  : type paths.
    path:paths path
    -> issue_link_code:issue_link_code option
    -> user_id:string
    -> sender_team_id:string option
    -> Access.decision
    -> string option
  =
  fun ~path ~issue_link_code ~user_id ~sender_team_id decision ->
  match path with
  | Ambient | Home -> None
  | Turn ->
    (match issue_link_code with
     | None -> None
     | Some issue ->
       if not (asks_for_a_link decision)
       then None
       else (
         match
           ( Option.map Authz_types.Slack_team_id.of_string sender_team_id
           , Authz_types.Slack_user_id.of_string user_id )
         with
         | Some (Ok team_id), Ok slack_user_id -> Some (issue ~team_id ~slack_user_id)
         | (None | Some (Error (_ : Authz_id.error))), (Ok _ | Error (_ : Authz_id.error))
         | Some (Ok _), Error (_ : Authz_id.error) -> None))
;;

let not_linked_notice = function
  | Some url ->
    "이 Slack 계정은 masc 계정에 연결되어 있지 않습니다. 여기에서 연결한 뒤 다시 말을 걸어 주세요: "
    ^ url
  | None ->
    "이 Slack 계정은 masc 계정에 연결되어 있지 않습니다. 연결 페이지 주소는 운영자에게 물어 주세요."
;;

let not_allowed_notice = "이 Slack 계정에 연결된 masc 계정은 이 Keeper와 대화할 수 없습니다."

let told_on : type paths. paths path -> string -> string option =
  fun path notice ->
  match path with
  | Turn -> Some notice
  | Ambient | Home -> None
;;

let not_linked ~path ~link_page =
  Turned_away
    { notice = told_on path (not_linked_notice link_page)
    ; receipt = Ok (Gw.Intentionally_ignored Gw.Sender_not_linked)
    }
;;

let not_allowed ~path =
  Turned_away
    { notice = told_on path not_allowed_notice
    ; receipt = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    }
;;

let verdict : type paths. path:paths path -> link_page:string option -> Access.decision -> paths verdict =
  fun ~path ~link_page -> function
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Links_not_in_force -> Admitted
  | Access.Guest { grant; linked } ->
    (match path with
     | Turn -> Guest_admitted grant
     | Ambient | Home ->
       (* Neither takes a guest: turned away as the link left them, told
          nothing. *)
       if linked then not_allowed ~path else not_linked ~path ~link_page)
  | Access.Not_linked | Access.Guest_refused { linked = false; refusal = _ } ->
    not_linked ~path ~link_page
  | Access.Linked_not_allowed (_ : Access.refusal) | Access.Guest_refused { linked = true; refusal = _ }
    -> not_allowed ~path
  | Access.Zone_uncertain uncertain ->
    Turned_away
      { notice = None
      ; receipt = Error (Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
      }
  | Access.No_access_environment ->
    Turned_away { notice = None; receipt = Ok (Gw.Intentionally_ignored Gw.Sender_unjudged) }
;;

let path_label : type paths. paths path -> string = function
  | Turn -> "turn"
  | Ambient -> "ambient"
  | Home -> "home"
;;

(* What the authorization said, for the operator: a permission and the name
   of a permission set, never message text. *)
let refusal_detail = function
  | Access.Lacks_turn_permission { person = _; reason } -> Auth_gate.reason_to_string reason
  | Access.Link_revocation_pending
  | Access.Principal_inactive (_ : Authz_types.User_id.t)
  | Access.Principal_revocation_pending (_ : Authz_types.User_id.t)
  | Access.Keeper_refuses (_ : Authz_types.User_id.t) -> "-"
;;

let gate
  : type paths.
    path:paths path
    -> tell:(string -> unit)
    -> issue_link_code:issue_link_code option
    -> keeper_name:string
    -> channel_id:string
    -> event_id:string
    -> user_id:string
    -> sender_team_id:string option
    -> place:Access.place
    -> paths verdict
  =
  fun ~path ~tell ~issue_link_code ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place ->
  let decision =
    Access.decide
      (Runtime_account_access.keeper_access_environment ())
      ~keeper:keeper_name
      ~sender_team_id
      ~sender_user_id:user_id
      ~place
  in
  let link_page =
    link_page_url
      ~base_url:(Env_config_core.masc_http_base_url_opt ())
      ~sender_team_id
      ~code:(link_code ~path ~issue_link_code ~user_id ~sender_team_id decision)
  in
  let turned_away detail =
    Log.Server.info
      "Slack sender turned away path=%s keeper=%s channel=%s user=%s team=%s event=%s decision=%s detail=%s"
      (path_label path) keeper_name channel_id user_id
      (Option.value sender_team_id ~default:"(none)")
      event_id (Access.decision_code decision) detail
  in
  (match decision with
   | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Links_not_in_force -> ()
   | Access.Guest { grant = _; linked = _ } ->
     (match path with
      | Turn -> ()
      | Ambient | Home -> turned_away "a guest is answered on the turn path only")
   | Access.Not_linked -> turned_away "-"
   | Access.Linked_not_allowed refusal -> turned_away (refusal_detail refusal)
   | Access.Guest_refused { linked = _; refusal } ->
     turned_away (Authz_slack_guest.refusal_to_string refusal)
   | Access.Zone_uncertain uncertain ->
     Log.Server.error
       "Slack sender not judged, the authorization zone is uncertain path=%s keeper=%s channel=%s event=%s: %s"
       (path_label path) keeper_name channel_id event_id (Authz_zone.uncertain_detail uncertain)
   | Access.No_access_environment ->
     Log.Server.error
       "Slack sender not judged, the process published no access path=%s keeper=%s channel=%s event=%s"
       (path_label path) keeper_name channel_id event_id);
  let verdict = verdict ~path ~link_page decision in
  (match verdict with
   | Turned_away { notice = Some text; receipt = _ } -> tell text
   | Turned_away { notice = None; receipt = _ } | Admitted -> ()
   | Guest_admitted (_ : Authz_types.Slack_guest_grant_id.t) -> ());
  verdict
;;

let presser_of_decision = function
  | Access.Links_not_in_force -> Slack_tool_approval.Links_not_in_force
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t) -> Slack_tool_approval.Linked_and_allowed
  | ( Access.Guest { grant = _; linked = _ }
    | Access.Not_linked
    | Access.Linked_not_allowed (_ : Access.refusal)
    | Access.Guest_refused { linked = _; refusal = _ }
    | Access.Zone_uncertain (_ : Authz_zone.uncertain)
    | Access.No_access_environment ) as refused ->
    Slack_tool_approval.Not_allowed (Access.decision_code refused)
;;

type presser_judgment =
  { presser : Slack_tool_approval.presser
  ; operator_keeper : bool
  }

let judge_presser ~keeper_name ~user_team_id ~user_id =
  let { Access.decision; operator_keeper } =
    Access.decide_presser
      (Runtime_account_access.keeper_access_environment ())
      ~keeper:keeper_name
      ~sender_team_id:user_team_id
      ~sender_user_id:user_id
  in
  match decision with
  | Access.Zone_uncertain uncertain ->
    Log.Server.error
      "Slack tool approval not judged, the authorization zone is uncertain keeper=%s user=%s: %s"
      keeper_name user_id (Authz_zone.uncertain_detail uncertain);
    Error (Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Guest { grant = _; linked = _ }
  | Access.Not_linked
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Guest_refused { linked = _; refusal = _ }
  | Access.Links_not_in_force
  | Access.No_access_environment -> Ok { presser = presser_of_decision decision; operator_keeper }
;;

let approval_refusal_notice = function
  | Slack_tool_approval.Not_an_operator_keeper ->
    "Slack에서는 Operator Keeper의 도구 승인만 받습니다. 대시보드 또는 TUI에서 승인해 주세요."
  | Slack_tool_approval.Presser_not_allowed (_ : string) ->
    "이 도구 승인 요청은 이 Keeper를 다룰 수 있는 masc 계정에 연결된 Slack 계정만 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
  | Slack_tool_approval.No_clicking_user
  | Slack_tool_approval.No_user_only_operator
  | Slack_tool_approval.Blank_user_only_operator
  | Slack_tool_approval.Not_the_user_only_operator { clicking = _; operator_id = _ } ->
    "이 도구 승인 요청은 설정된 운영자만 Slack에서 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
;;
