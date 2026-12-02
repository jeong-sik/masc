(* This module writes and reads the body of the record that
   issues or revokes an external guest Player credential (D2). A caller that
   holds the token of a live one acts only with [CanPlayMachine]. *)

(** The body of a record of a Player credential (D2): a credential that was
    issued with an expiry, or one that was revoked.

    {b Secret.} The log never holds the secret of a credential, only
    {!Authz_credential_token.Player_credential.secret_digest} of the token.

    {b Body.} An object whose first member is [event]. An issued credential is
    [{"event":"issued","credential_id":...,"player_name":...,"secret_digest":...,"expires_at_ms":...}]
    and a revoked one is [{"event":"revoked","credential_id":...}], with the
    members in this order. The labels are on disk and renaming one orphans
    every record written with it. *)

type t =
  | Issued of
      { credential_id : Authz_types.Player_credential_id.t
      ; player_name : Authz_types.Player_name.t
      ; secret_digest : Authz_credential_token.Player_credential.Digest.t
      ; expires_at_ms : int
      }
  | Revoked of { credential_id : Authz_types.Player_credential_id.t }

val credential_id : t -> Authz_types.Player_credential_id.t
val equal : t -> t -> bool

(** The body of the record. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of a Player credential record. *)
type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_credential_id of Authz_id.error
  | Invalid_player_name of Authz_id.error
  | Invalid_secret_digest

val error_to_string : error -> string

(** Reads a body. *)
val of_body : Authz_body.t -> (t, error) result
