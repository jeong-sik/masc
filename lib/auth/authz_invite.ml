(* See the interface. *)

open Authz_types
open Authz_records
module E = Authz_invite_event

open Result.Syntax

type gives =
  | Role of E.role
  | Narrowed_member of Permission_set_id.t

type issued =
  { invite_id : Invite_id.t
  ; token : string
  ; expires_at_ms : int
  ; role : E.role
  }

let lifetime_ms = Authz_activation.admin_invitation_lifetime_ms

let write zone ~admin event =
  Authz_write.write zone ~author:(Author.person admin) ~kind:Authz_record.Kind.Invite (E.to_body event)
;;

let issue ?request_id zone ~admin ~draw ~now_ms gives =
  let* invite_id =
    match request_id with
    | Some id -> Ok id
    | None ->
      Authz_write.draw_id ~draw ~of_string:Invite_id.of_string ~taken:(fun invite_id ->
        Option.is_some (Authz_invite_state.find (Authz_zone.snapshot zone).state.invites invite_id))
  in
  let token = draw () in
  let token_digest = E.Token_digest.of_token token in
  let expires_at_ms = now_ms () + lifetime_ms in
  let event, role =
    match gives with
    | Role role -> E.Issued { invite_id; token_digest; expires_at_ms; role }, role
    | Narrowed_member permission_set_id ->
      E.Issued_narrowed { invite_id; token_digest; expires_at_ms; permission_set_id }, E.Member
  in
  let* () = write zone ~admin event in
  Ok { invite_id; token; expires_at_ms; role }
;;

let revoke zone ~admin invite_id = write zone ~admin (E.Revoked { invite_id })
