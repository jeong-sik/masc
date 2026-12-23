(* This module issues external guest Player credentials and decides what a
   Player credential token acts as (D2). A token it lets through acts ONLY with
   [CanPlayMachine] and is denied all workspace state. *)

(** Issues a guest Player credential for [player_name] expiring at
    [expires_at_ms]. [author] must be [Author.Local_operator] or an active
    Admin [Human]. *)
val issue
  :  Authz_zone.t
  -> author:Authz_records.Author.t
  -> player_name:Authz_types.Player_name.t
  -> expires_at_ms:int
  -> draw:(unit -> string)
  -> (Authz_credential_token.Player_credential.t, Authz_write.error) result

(** What a guest Player credential acts as. *)
type signed_in =
  { player_name : Authz_types.Player_name.t
  ; credential_id : Authz_types.Player_credential_id.t
  ; expires_at_ms : int
  }

(** Why a Player credential token does not act. *)
type refusal =
  | Unknown
  | Ended
  | Expired
  | Secret_differs
  | Revocation_pending

val refusal_to_string : refusal -> string

(** Authenticates a Player credential token against one trusted snapshot at
    [now_ms]. *)
val authenticate
  :  Authz_zone.trusted
  -> now_ms:int
  -> Authz_credential_token.Player_credential.t
  -> (signed_in, refusal) result

(** Revokes a guest Player credential. [author] must be [Author.Local_operator]
    or an active Admin [Human]. *)
val revoke
  :  Authz_zone.t
  -> author:Authz_records.Author.t
  -> Authz_types.Player_credential_id.t
  -> (unit, Authz_write.error) result
