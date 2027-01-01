(* See the interface. *)

module Pats = Authz_pat_state
module R = Login_routes
module S = Authz_state
module Sessions = Authz_session_state
module Subject = Authz_records.Subject
module T = Authz_types
module Use = Authz_credential_use

open Result.Syntax

type field = string * Yojson.Safe.t

(* ---- how a credential is shown ---- *)

let or_null to_json = function
  | None -> `Null
  | Some value -> to_json value
;;

let milliseconds ms = `Int ms
let text value = `String value

let recorded_since zone =
  "recorded_since_ms", or_null milliseconds (Use.since_ms (Authz_zone.uses zone))
;;

let last_use zone credential =
  let use = Use.find (Authz_zone.uses zone) credential in
  [ "last_used_at_ms", or_null milliseconds (Option.map (fun (use : Use.use) -> use.at_ms) use)
  ; "client", or_null text (Option.bind use (fun (use : Use.use) -> use.client))
  ]
;;

let status_of_active state subject =
  "status", `String (if S.is_held state subject then "revocation_pending" else "open")
;;

let session zone state ~current (session_id, { Sessions.issued_at_ms; _ }) =
  [ "session_id", `String (T.Session_id.to_string session_id)
  ; "issued_at_ms", `Int issued_at_ms
  ; "expires_at_ms", `Int (issued_at_ms + Sessions.lifetime_ms)
  ; status_of_active state (Subject.Session session_id)
  ; "current", `Bool (T.Session_id.equal session_id current)
  ]
  @ last_use zone (Use.Session session_id)
;;

(* [find_active] decides, so the expiry rule stays in one place. *)
let pat_status state ~now_ms pat_id =
  match Pats.find_active state.S.pats pat_id ~now_ms with
  | Ok (_ : Pats.pat) -> status_of_active state (Subject.Pat pat_id)
  | Error Pats.Expired -> "status", `String "expired"
  | Error Pats.Ended -> "status", `String "revoked"
  | Error Pats.Unknown -> "status", `String "unknown"
;;

let pat zone state ~now_ms (pat_id, { Pats.name; scope; expires_at_ms; issued_at_ms; _ }) =
  let* scope = Authz_scope_body.to_body scope in
  Ok
    ([ "pat_id", `String (T.Pat_id.to_string pat_id)
     ; "name", or_null (fun name -> text (Authz_name.to_string name)) name
     ; "scope", Authz_body.to_yojson scope
     ; "issued_at_ms", `Int issued_at_ms
     ; "expires_at_ms", or_null milliseconds expires_at_ms
     ; pat_status state ~now_ms pat_id
     ]
     @ last_use zone (Use.Pat pat_id))
;;

(* ---- why a record was not written ---- *)

type unwritten =
  | Not_yours_to_end  (** Nothing has the id, or it is somebody else's. *)
  | Session_ended of T.Session_id.t
  | Pat_revoked of T.Pat_id.t
  | Not_allowed  (** The author does not act now, or is blocked. *)
  | Unavailable  (** The store or the log does not take a record now. *)
  | Defect  (** The record this server made is wrong: a bug here. *)

(* The person of a session writes these records under ids that the server drew
   or that came with the request. What is left as a defect cannot come of
   that. *)
let session_unwritten ~detail = function
  | Sessions.Not_issued session_id | Sessions.Not_the_owner { session_id; author = _ } ->
    ( Not_yours_to_end
    , Printf.sprintf "no session %s is yours to end" (T.Session_id.to_string session_id) )
  | Sessions.Already_ended id -> Session_ended id, detail
  | Sessions.User_not_active (_ : T.User_id.t) -> Not_allowed, detail
  | Sessions.Already_issued (_ : T.Session_id.t)
  | Sessions.Issued_for_another _
  | Sessions.Not_a_human (_ : T.Principal.t)
  | Sessions.Not_a_session_author (_ : Authz_records.Author.t) -> Defect, detail
;;

let pat_unwritten ~detail = function
  | Pats.Not_issued pat_id | Pats.Not_the_owner { pat_id; author = _ } ->
    Not_yours_to_end, Printf.sprintf "no PAT %s is yours to end" (T.Pat_id.to_string pat_id)
  | Pats.Already_revoked id -> Pat_revoked id, detail
  | Pats.User_not_active (_ : T.User_id.t) -> Not_allowed, detail
  | Pats.Already_issued (_ : T.Pat_id.t)
  | Pats.Issued_for_another _
  | Pats.Not_a_human (_ : T.Principal.t)
  | Pats.Not_a_pat_author (_ : Authz_records.Author.t) -> Defect, detail
;;

(* Only the credential itself, the author, and the mode can refuse the record.
   The other refusals are of other kinds of record, or of a record that closes
   a reduction, which this one does not. *)
let state_unwritten ~detail = function
  | S.Session refusal -> session_unwritten ~detail refusal
  | S.Pat refusal -> pat_unwritten ~detail refusal
  | S.Author_inactive (_ : T.User_id.t) | S.Revocation_pending (_ : Subject.t) ->
    Not_allowed, detail
  | S.Before_bootstrap (_ : Authz_record.Kind.t) | S.Accounts_off (_ : Authz_record.Kind.t) ->
    Unavailable, detail
  | S.Session_unreadable _
  | S.Pat_unreadable _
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
  | S.Slack_link_unreadable _
  | S.Slack_link _
  | S.Slack_guest_unreadable _
  | S.Slack_guest _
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
  | S.Permission_set_unreadable _
  | S.Permission_set_attachment_unreadable _
  | S.Permission_set _
  | S.Purge _ -> Defect, detail
;;

let unwritten error =
  let detail = Authz_write.error_to_string error in
  match Authz_write.cause error with
  | Authz_write.State_refused refusal -> state_unwritten ~detail refusal
  | Authz_write.Not_built -> Defect, detail
  | Authz_write.Zone_unavailable -> Unavailable, detail
;;

let status_of = function
  | Not_yours_to_end -> R.Not_found_404
  | Session_ended _ | Pat_revoked _ -> R.Conflict_409
  | Not_allowed -> R.Forbidden_403
  | Unavailable -> R.Service_unavailable_503
  | Defect -> R.Internal_error_500
;;

let refused ?(fields = []) error =
  let reason, sentence = unwritten error in
  (* Missing and foreign ids deliberately keep the same 404. Only
     a recorded end supplies the subject of a 409. *)
  let fields =
    match reason with
    | Session_ended id ->
      ("code", `String "session_already_ended") :: ("session_id", `String (T.Session_id.to_string id)) :: fields
    | Pat_revoked id ->
      ("code", `String "pat_already_revoked") :: ("pat_id", `String (T.Pat_id.to_string id)) :: fields
    | Not_yours_to_end | Not_allowed | Unavailable | Defect -> fields
  in
  R.json (status_of reason) (("error", `String sentence) :: fields)
;;

let end_each end_one ids =
  let rec go ended = function
    | [] -> Ok ended
    | id :: rest ->
      (match end_one id with
       | Ok () -> go (ended + 1) rest
       | Error error ->
         (match unwritten error with
          | (Session_ended _ | Pat_revoked _), (_ : string) -> go ended rest
          | (Not_yours_to_end | Not_allowed | Unavailable | Defect), (_ : string) ->
            Error (ended, error)))
  in
  go 0 ids
;;
