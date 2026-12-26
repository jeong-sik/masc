(* An Admin's browser issues and revokes invitations
   through these routes. The answer to an issue holds the token of the
   invitation, and whoever holds it joins the installation. *)

(** What the invitation routes answer (plan C6 ③, issue #51483):
    [POST /api/v1/auth/invites] issues an invitation,
    [DELETE /api/v1/auth/invites/<id>] revokes one ({!Authz_invite}), and
    [GET /api/v1/auth/invites] lists them (plan L2d).

    A write acts through a browser session ({!Login_routes.acting}): it
    changes something, so it comes from this origin with the CSRF token of the
    session. The session's principal is the author of the record, and the
    state decides whether that principal is an Admin. Every answer is JSON
    with [cache-control: no-store]; a refusal is [{"error": ...}].

    Like {!Login_routes}, this module holds no HTTP type. *)

(** [/api/v1/auth/invites], the path of the collection. An invitation is at
    [<path>/<invite_id>]. *)
val path : string

(** [body] is [{"role": ...}] with ["member"], ["admin"] or ["player"], and no
    other member; anything else is a 400. The answer is a 200
    [{"invite_id": ..., "role": ..., "expires_at_ms": ..., "link": ...}].
    [link] is [/accounts/invite#<token>], a reference on this server: the
    page that asked puts its own origin in front of it, and the server names
    no address of its own. The token is in no other answer and in no record,
    so a link that is lost is revoked and issued again. A principal that is
    not an Admin gets a 403. *)
val issue : Login_routes.t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** The invitations for an Admin's browser: a 200 [{"invites": [...]}], one
    object per invitation in the order of the ids, revoked and spent ones
    included. An invitation has [invite_id], [role] (["member"], ["admin"] or
    ["player"]), [issuer] ([{"kind": "local_operator"}] or
    [{"kind": "admin", "user_id": ...}]), [expires_at_ms], [status] and, when
    spent, the [user_id] of the principal that the admission made. [status]
    is ["open"], ["expired"], ["revocation_pending"] (open, but its revocation
    was not recorded and the external store holds it: no one joins through
    it, and a revoke retries it, design 8.3), ["issuer_ended"] (open, but its
    issuer is no longer an Admin that acts, so no one joins through it:
    {!Authz_state.issuer_acts}; it opens again if the issuer acts as an Admin
    again, and a revoke closes it for good), ["revoked"] or ["consumed"].
    ["expired"] is an open invitation whose [expires_at_ms] is not after the
    earliest time an admission can be judged at: the clock of [t.now], or
    the latest time of the log when that is later, as {!Authz_state} refuses
    an admission whose time is before it. An admission is judged with the
    clock of the zone; the server gives the zone and [t.now] the same
    real-time clock. An expired invitation is revoked as any other. No token
    and no digest is in the answer. The request is a read
    ({!Authz_browser_request.Safe}), so it needs no CSRF token; the session
    and the role are read in one trusted snapshot
    ({!Login_routes.admin_reading}). A principal that is not an Admin gets a
    403. *)
val list : Login_routes.t -> Authz_browser_request.request -> Login_routes.answer

(** [invite_id] is the [<id>] of the path; one that is not an id is a 400.
    The answer is a 204, a 404 for an id no invitation had, and a 409 for an
    invitation that was revoked or that a person joined through. An
    invitation that expired and that no one spent is open, and is revoked as
    any other. *)
val revoke : Login_routes.t -> Authz_browser_request.request -> invite_id:string -> Login_routes.answer
