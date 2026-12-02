(* This is what the Player credential records of the
   authorization log add up to. A credential that this module holds open lets
   the holder of its token act only with [CanPlayMachine] until expiry or
   revocation (D2). *)

(** The external guest Player credentials that the [player_credential] records
    of [authz.jsonl] add up to (D2). {!Authz_state} keeps one of these as its
    field and hands it every such record of a bootstrapped log.

    {b Who may write.} The local operator or an active human Admin issues and
    revokes Player credentials. Non-admin humans, services, and system authors
    write none. *)

type status =
  | Open
  | Revoked

type credential = private
  { player_name : Authz_types.Player_name.t
  ; secret_digest : Authz_credential_token.Player_credential.Digest.t
  ; issued_at_ms : int
  ; expires_at_ms : int
  ; status : status
  }

type t

val empty : t
val find : t -> Authz_types.Player_credential_id.t -> credential option

(** Every credential with its id, in the order of the ids. *)
val bindings : t -> (Authz_types.Player_credential_id.t * credential) list

(** Open credentials for [player_name] that have not expired at [now_ms]. *)
val active_for_name
  :  t
  -> now_ms:int
  -> Authz_types.Player_name.t
  -> (Authz_types.Player_credential_id.t * credential) list

(** Why a credential does not act at [now_ms]. *)
type inactive =
  | Unknown
  | Ended
  | Expired

val find_active
  :  t
  -> Authz_types.Player_credential_id.t
  -> now_ms:int
  -> (credential, inactive) result

type refusal =
  | Already_issued of Authz_types.Player_credential_id.t
  | Not_issued of Authz_types.Player_credential_id.t
  | Already_revoked of Authz_types.Player_credential_id.t
  | Author_is_not_an_admin of Authz_types.Principal.t
  | Not_a_credential_author of Authz_records.Author.t

val refusal_to_string : refusal -> string

(** What one Player credential record does to the credentials. *)
val apply
  :  t
  -> author:Authz_records.Author.t
  -> at_ms:int
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> Authz_player_credential_event.t
  -> (t, refusal) result
