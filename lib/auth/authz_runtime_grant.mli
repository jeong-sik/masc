(* Writes delegated Runtime grants and their revocations to the authorization
   zone. Only the active human owner of a Runtime may delegate or revoke grants
   on it (RFC a-person-is-narrowed-inside-their-role 3.1). *)

type error =
  | Id_not_drawn of Authz_id.error
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error

val error_to_string : error -> string

(** Issues a delegated grant on [runtime_id] to [grantee] authored by
    [user_id], retrying up to 3 times if [draw] yields an already-named grant
    id. *)
val issue
  :  Authz_zone.t
  -> user_id:Authz_types.User_id.t
  -> runtime_id:Authz_types.Runtime_id.t
  -> grantee:Authz_types.User_id.t
  -> allowed_effects:Authz_types.Effect.Set.t
  -> expires_at_ms:int option
  -> draw:(unit -> string)
  -> (Authz_types.Grant_id.t, error) result

(** Revokes the delegated grant [grant_id] by appending a
    [Permission_revocation] record naming [Subject.Grant grant_id].
    {!Authz_zone.commit} automatically closes any held aborted revocation on
    the same grant. *)
val revoke
  :  Authz_zone.t
  -> user_id:Authz_types.User_id.t
  -> grant_id:Authz_types.Grant_id.t
  -> (unit, error) result
