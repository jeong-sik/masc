(* See the interface. *)

module R = Login_routes
module S = Authz_state
module Flow = Slack_link_flow

type t =
  | Bad_request
  | Keeper_app_unavailable
  | Keeper_login_unavailable
  | Workspace_differs
  | Not_finished
  | Signed_out
  | Another_person
  | Several_sessions
  | Not_allowed
  | Not_configured
  | Not_found
  | Unlink_pending
  | Already_linked
  | Internal_error
  | Bad_gateway
  | Unavailable

let status = function
  | Keeper_app_unavailable | Keeper_login_unavailable -> R.Service_unavailable_503
  | Workspace_differs -> R.Forbidden_403
  | Bad_request -> R.Bad_request_400
  | Not_finished | Signed_out -> R.Unauthorized_401
  | Another_person | Several_sessions | Not_allowed -> R.Forbidden_403
  | Not_configured | Not_found -> R.Not_found_404
  | Unlink_pending | Already_linked -> R.Conflict_409
  | Internal_error -> R.Internal_error_500
  | Bad_gateway -> R.Bad_gateway_502
  | Unavailable -> R.Service_unavailable_503
;;

let sentence = function
  | Keeper_app_unavailable -> "이 Keeper의 Slack 앱 연결을 확인한 뒤 주인 등록을 다시 시작해 주세요."
  | Keeper_login_unavailable ->
    "이 Keeper의 앱에는 Slack 로그인이 설정되어 있지 않아요. 「코드로 주인 등록」을 쓰거나 서버 관리자에게 로그인 설정을 요청해 주세요."
  | Workspace_differs -> "이 Keeper의 Slack 앱을 설치한 워크스페이스로 로그인해 주세요."
  | Bad_request -> "Slack에서 돌아온 요청을 읽을 수 없어요."
  | Not_finished -> "Slack 계정 연결이 끝나지 않았어요. 처음부터 다시 해 주세요."
  | Signed_out -> "연결을 시작한 로그인이 끝났어요. 다시 로그인한 뒤 처음부터 해 주세요."
  | Another_person -> "연결을 시작한 사람과 지금 로그인한 사람이 달라요."
  | Several_sessions -> "이 브라우저에 로그인이 여러 개 남아 있어요. 로그아웃한 뒤 처음부터 해 주세요."
  | Not_allowed -> "이 계정은 Slack 계정을 연결할 수 없어요."
  | Not_configured -> "이 서버에는 Slack 연결이 설정되어 있지 않아요."
  | Not_found -> "이 연결은 없어요."
  | Unlink_pending -> "계정 설정에서 Slack 연결 끊기를 다시 마친 뒤 주인 인증을 해 주세요."
  | Already_linked -> "이 Slack 계정은 이미 연결되어 있어요. 연결을 끊은 뒤에 다시 연결할 수 있어요."
  | Internal_error -> "서버가 연결을 마치지 못했어요."
  | Bad_gateway -> "Slack이 예상과 다르게 답했어요. 다시 해 주세요."
  | Unavailable -> "지금은 서버가 연결을 받을 수 없어요. 잠시 뒤에 다시 해 주세요."
;;

(* ---- what the zone says of a link record ---- *)

(* The person of the session writes a record about their own link, so the
   state refuses it for these reasons. The link of another person gets the
   answer of an id that names nothing. The last four mean a bug: the route
   links for the session's own human principal, with an id it drew. *)
let of_link_refusal : Authz_slack_link_state.refusal -> t = function
  | Authz_slack_link_state.Account_already_linked (_ : Authz_types.Slack_link_id.t) -> Already_linked
  | Authz_slack_link_state.Owner_registration_refused
  | Authz_slack_link_state.User_not_active (_ : Authz_types.User_id.t) -> Not_allowed
  | Authz_slack_link_state.Not_linked (_ : Authz_types.Slack_link_id.t)
  | Authz_slack_link_state.Not_the_owner (_ : Authz_types.Slack_link_id.t) -> Not_found
  | Authz_slack_link_state.Link_id_used (_ : Authz_types.Slack_link_id.t)
  | Authz_slack_link_state.Linked_for_another _
  | Authz_slack_link_state.Not_a_human (_ : Authz_types.Principal.t)
  | Authz_slack_link_state.Not_a_link_author (_ : Authz_records.Author.t) -> Internal_error
;;

(* Only the link itself, the author, and the mode can refuse a link record;
   the other refusals are of other kinds of record. *)
let of_state_refusal = function
  | S.Slack_link refusal -> of_link_refusal refusal
  | S.Revocation_pending (Authz_records.Subject.Slack_link _) -> Unlink_pending
  | S.Author_inactive (_ : Authz_types.User_id.t) | S.Revocation_pending
      (Grant _ | Credential _ | Principal _ | Runtime _ | Session _ | Pat _ | Service_credential _
      | Player_credential _ | Invite _ | Registration _ | Policy _ | Keeper_conversation _ | Slack_guest_grant _) ->
    Not_allowed
  | S.Before_bootstrap (_ : Authz_record.Kind.t) | S.Accounts_off (_ : Authz_record.Kind.t) -> Unavailable
  | S.Slack_link_unreadable _
  | S.Slack_guest_unreadable _
  | S.Slack_guest _
  | S.Pat_unreadable _
  | S.Pat _
  | S.Registration_unreadable _
  | S.Registration _
  | S.Mode_event_unreadable _
  | S.Mode _
  | S.Invite_unreadable _
  | S.Invite _
  | S.Admission_unreadable _
  | S.Admission _
  | S.Admin_assignment_unreadable _
  | S.Admin_assignment _
  | S.Admin_grant _
  | S.Principal_unreadable _
  | S.Principal_event _
  | S.Kind_not_read _
  | S.Admission_behind_log _
  | S.Closes_without_reduction
  | S.Closes_not_held _
  | S.Cancel_unreadable _
  | S.Canceller_is_not_an_admin _
  | S.Cancel_not_held _
  | S.Cancel_subject_differs _
  | S.Canceller_owns_the_subject _
  | S.Cancel_owner_unknown _
  | S.Session_unreadable _
  | S.Session _
  | S.Service_credential_unreadable _
  | S.Service_credential _
  | S.Player_credential_unreadable _
  | S.Player_credential _
  | S.Provider_account_unreadable _
  | S.Provider_account _
  | S.Runtime_unreadable _
  | S.Runtime _
  | S.Runtime_grant_unreadable _
  | S.Runtime_grant _
  | S.Permission_revocation_unreadable _
  | S.Permission_revocation _
  | S.Keeper_unreadable _
  | S.Keeper _
  | S.Purge_unreadable _
  | S.Purge _
  | S.Permission_set_unreadable _
  | S.Permission_set_attachment_unreadable _
  | S.Permission_set _ -> Internal_error
;;

let of_link_error = function
  | Authz_slack_link.Commit_failed (Authz_zone.Refused refusal) -> of_state_refusal refusal
  | Authz_slack_link.Id_not_drawn (_ : Authz_id.error)
  | Authz_slack_link.Body_not_built (_ : Authz_body.error)
  | Authz_slack_link.Commit_failed (Authz_zone.Record_not_built _ | Authz_zone.Log_holds_records _) ->
    Internal_error
  | Authz_slack_link.Commit_failed
      ( Authz_zone.Store_stopped _
      | Authz_zone.Log_stopped _
      | Authz_zone.Uncertain _
      | Authz_zone.Store_holds_no_answer
      | Authz_zone.Store_entry_refused _
      | Authz_zone.Abort_not_confirmed _
      | Authz_zone.Settlement_not_written _
      | Authz_zone.Intent_not_written _
      | Authz_zone.Record_not_appended _
      | Authz_zone.Answer_not_written _ ) -> Unavailable
;;

let of_unbound : Flow.unbound -> t = function
  | Flow.Session_inactive (_ : Authz_session_state.inactive)
  | Flow.Session_revocation_pending
  | Flow.Person_inactive
  | Flow.Person_revocation_pending -> Signed_out
  | Flow.Session_of_another | Flow.Browser_of_another (_ : Authz_types.User_id.t) -> Another_person
;;

let of_exchange_error : Oidc_slack_exchange.error -> t = function
  | Oidc_slack_exchange.Token_unavailable (_ : string)
  | Oidc_slack_exchange.Token_answer_malformed
  | Oidc_slack_exchange.Keys_unavailable (_ : string) -> Bad_gateway
  | Oidc_slack_exchange.Token_refused { status = _; error = _ }
  | Oidc_slack_exchange.Identity_refused (_ : Oidc_slack.error) -> Not_finished
;;

let of_callback_error = function
  | Flow.Installation_changed -> Keeper_app_unavailable
  | Flow.Workspace_differs -> Workspace_differs
  | Flow.Refused_at_slack -> Not_finished
  | Flow.Zone_uncertain (_ : Authz_zone.uncertain) -> Unavailable
  | Flow.Not_bound unbound -> of_unbound unbound
  | Flow.Exchange_failed error -> of_exchange_error error
  | Flow.Link_refused error -> of_link_error error
;;
