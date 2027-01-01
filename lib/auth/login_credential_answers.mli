(* What a person reads of sessions and tokens, and what they
   are told when one was not ended, is written here once for every route. *)

(** What the routes of credentials share (RFC
    a-person-sees-and-ends-where-they-are-signed-in, section 3): how one
    credential is shown, and what a record that was not written answers. No
    answer holds a token, a cookie or a digest. *)

(** A member of a JSON object. *)
type field = string * Yojson.Safe.t

(** [recorded_since_ms]: since when the zone records each use of a credential
    ({!Authz_credential_use.since_ms}), or [null] when nobody records. A
    credential that shows no last use was not used since then, which is not the
    same as never. *)
val recorded_since : Authz_zone.t -> field

(** [status] of a credential that the caller found active: ["open"], or
    ["revocation_pending"] when an end of it was given up before it reached the
    log (design 8.3). It does not act then, and ending it again closes that. *)
val status_of_active : Authz_state.t -> Authz_records.Subject.t -> field

(** A session: [session_id], [issued_at_ms], [expires_at_ms], [status]
    ({!status_of_active}), [current], [last_used_at_ms] and [client]. The caller
    found it active. [current] is whether it is the session [current]. *)
val session
  :  Authz_zone.t
  -> Authz_state.t
  -> current:Authz_types.Session_id.t
  -> Authz_types.Session_id.t * Authz_session_state.session
  -> field list

(** A PAT: [pat_id], [name], [scope], [issued_at_ms], [expires_at_ms],
    [status], [last_used_at_ms] and [client]. [name] is [null] for a PAT of
    before there were names. [status] is what {!Authz_pat_state.find_active}
    says at [now_ms]: ["open"], ["expired"] or ["revoked"], and
    ["revocation_pending"] as for a session. ["unknown"] means the state lost
    an id that it listed, which is a bug. *)
val pat
  :  Authz_zone.t
  -> Authz_state.t
  -> now_ms:int
  -> Authz_types.Pat_id.t * Authz_pat_state.pat
  -> (field list, Authz_body.error) result

(** [last_used_at_ms] and [client], both [null] for a credential that was not
    used since {!recorded_since}. *)
val last_use : Authz_zone.t -> Authz_credential_use.credential -> field list

(** The answer when a record that ends a session or a PAT, or issues a PAT, was
    not written: [error], and [fields] after it.

    A 404 when no session or PAT has the id, and the same 404 when the author is
    neither its owner nor an Admin, so it says nothing of what others have. A
    409 for one that ended already, with [code] and the corresponding
    [session_id] or [pat_id]. A 403 for an author who does not act now, and
    a 503 when the store or the log does not take a record. A 500 is a record
    that this server made wrong. *)
val refused : ?fields:field list -> Authz_write.error -> Login_routes.answer

(** Ends each in turn, and how many it ended. One that was ended meanwhile is
    passed over and not counted. The first that is not written for another
    reason stops it: the error, with how many were ended before. *)
val end_each
  :  ('id -> (unit, Authz_write.error) result)
  -> 'id list
  -> (int, int * Authz_write.error) result
