(* See the interface. *)

open Authz_types
open Authz_records
module E = Authz_invite_event

open Result.Syntax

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

let issue zone ~admin ~draw ~now_ms role =
  let* invite_id =
    Authz_write.draw_id ~draw ~of_string:Invite_id.of_string ~taken:(fun invite_id ->
      Option.is_some (Authz_invite_state.find (Authz_zone.snapshot zone).state.invites invite_id))
  in
  let token = draw () in
  let expires_at_ms = now_ms () + lifetime_ms in
  let* () =
    write
      zone
      ~admin
      (E.Issued { invite_id; token_digest = E.Token_digest.of_token token; expires_at_ms; role })
  in
  Ok { invite_id; token; expires_at_ms; role }
;;

let revoke zone ~admin invite_id = write zone ~admin (E.Revoked { invite_id })
