(* See the interface. *)

open Authz_types
open Authz_records
module Token = Authz_credential_token.Pat

open Result.Syntax

let kind = Authz_record.Kind.Pat

(* The token of a new PAT, and the record that issues it. *)
let prepare ?name zone ~user_id ~draw ~scope ~expires_at_ms =
  let* pat_id =
    Authz_write.draw_id ~draw ~of_string:Pat_id.of_string ~taken:(fun pat_id ->
      Option.is_some (Authz_pat_state.find (Authz_zone.snapshot zone).state.pats pat_id))
  in
  let token = Token.draw pat_id in
  let secret_digest = Token.secret_digest token in
  Ok
    ( token
    , Authz_pat_event.to_body
        (Authz_pat_event.Issued { pat_id; user_id; secret_digest; scope; expires_at_ms; name }) )
;;

let issue ?name zone ~user_id ~draw ~scope ~expires_at_ms =
  let* token, body = prepare ?name zone ~user_id ~draw ~scope ~expires_at_ms in
  let* () = Authz_write.write zone ~author:(Author.person user_id) ~kind body in
  Ok token
;;

let issue_if ?name zone ~guard ~user_id ~draw ~scope ~expires_at_ms =
  let* token, body = prepare ?name zone ~user_id ~draw ~scope ~expires_at_ms in
  let* checked = Authz_write.commit_if zone ~guard ~author:(Author.person user_id) ~kind body in
  Ok (Result.map (fun (_ : Authz_zone.committed) -> token) checked)
;;

type signed_in =
  { user_id : User_id.t
  ; pat_id : Pat_id.t
  ; pat_scope : Pat_scope.t
  }

type refusal =
  | Unknown
  | Ended
  | Expired
  | Secret_differs
  | Revocation_pending
  | Principal_revocation_pending of User_id.t

let refusal_to_string = function
  | Unknown -> "no PAT has the id of the token"
  | Ended -> "the PAT of the token was revoked, or its person was stopped after it was issued"
  | Expired -> "the PAT of the token has expired"
  | Secret_differs -> "the token does not carry the secret of its PAT"
  | Revocation_pending ->
    "a revocation of the PAT of the token was given up before it reached the log"
  | Principal_revocation_pending user_id ->
    Printf.sprintf
      "a revocation of the principal %s of the PAT was given up before it reached the log"
      (User_id.to_string user_id)
;;

let ms_per_second = 1000.

(* The record that stops a person cuts their open PATs off, so a PAT of someone
   who is not active has ended. *)
let authenticate (trusted : Authz_zone.trusted) ~now_ms token =
  let state = (trusted :> Authz_zone.snapshot).state in
  let pat_id = Token.id token in
  match Authz_pat_state.find_active state.pats pat_id ~now_ms with
  | Error Authz_pat_state.Unknown -> Error Unknown
  | Error Authz_pat_state.Ended -> Error Ended
  | Error Authz_pat_state.Expired -> Error Expired
  | Ok
      { Authz_pat_state.user_id
      ; secret_digest
      ; scope
      ; expires_at_ms
      ; name = _
      ; issued_at_ms = _
      ; status = _
      } ->
    if not (Token.Digest.equal secret_digest (Token.secret_digest token))
    then Error Secret_differs
    else if Authz_state.is_held state (Subject.Pat pat_id)
    then Error Revocation_pending
    else (
      match Authz_state.standing state user_id with
      | Authz_state.Inactive -> Error Ended
      | Authz_state.Held -> Error (Principal_revocation_pending user_id)
      | Authz_state.Acting ->
        let expires_at =
          Option.map (fun at_ms -> Float.of_int at_ms /. ms_per_second) expires_at_ms
        in
        Ok { user_id; pat_id; pat_scope = { Pat_scope.scope; expires_at } })
;;

let revoke zone ~user_id pat_id =
  let cut_off (state : Authz_state.t) =
    match Authz_pat_state.find state.pats pat_id with
    | Some { Authz_pat_state.status = Authz_pat_state.Cut_off; _ } ->
      Some (Authz_state.Pat (Authz_pat_state.Already_revoked pat_id))
    | Some { Authz_pat_state.status = Authz_pat_state.Open | Authz_pat_state.Revoked; _ } | None ->
      None
  in
  Authz_write.write_unless
    zone
    ~refused:cut_off
    ~author:(Author.person user_id)
    ~kind
    (Authz_pat_event.to_body (Authz_pat_event.Revoked { pat_id }))
;;
