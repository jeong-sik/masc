(* A Runtime owner's browser lists, issues, and revokes delegated Runtime
   grants through these routes. Even an Admin manages grants only on Runtimes
   they own (RFC a-person-is-narrowed-inside-their-role 3.1, §8 Q2). *)

(** What the delegated Runtime grant routes answer
    (RFC a-person-is-narrowed-inside-their-role 3.1):
    - [GET /api/v1/auth/runtimes/<id>/grants] lists delegated grants on the
      caller's Runtime;
    - [POST /api/v1/auth/runtimes/<id>/grants] issues a delegated grant to
      another active non-Player human principal;
    - [DELETE /api/v1/auth/runtimes/<id>/grants/<grant_id>] revokes a delegated
      grant via a [Permission_revocation] record naming [Subject.Grant].

    Every route checks the browser session via {!Login_routes.acting_reading}
    (safe [GET] needs no CSRF token; [POST] and [DELETE] require same-origin
    and the session's CSRF token). Every answer carries
    [cache-control: no-store]; a refusal is JSON [{"error": ...}].

    Runtimes owned by another person and unknown Runtimes both answer [404]
    with the same sentence so a caller (including an Admin) learns nothing of
    another person's Runtimes or grants. Player guests are refused with [403].

    Like {!Login_routes}, this module holds no HTTP type, and the routes are
    registered at boot ({!Server_login_http.add_routes}). *)

(** ["/api/v1/auth/runtimes/"], the prefix for Runtime grant endpoints. *)
val entry_prefix : string

(** [GET /api/v1/auth/runtimes/<runtime_id>/grants]. A 200
    [{"grants": [...]}] with one object per delegated grant recorded on
    [runtime_id] in log order: [grant_id], [runtime_id], [grantee],
    [allowed_effects], [expires_at_ms] (integer or [null]), and [status]
    (["open"], ["expired"], or ["revoked"]). When [expected_user] is supplied,
    a mismatch is refused with [403]. *)
val list
  :  expected_user:Login_routes.expected_user
  -> Login_routes.t
  -> Authz_browser_request.request
  -> runtime_id:string
  -> Login_routes.answer

(** [POST /api/v1/auth/runtimes/<runtime_id>/grants]. [body] is
    [{"grantee": "<user_id>", "allowed_effects": [...], "expires_at_ms": <int|null>}]
    with these three members in this order. [allowed_effects] is a non-empty,
    strictly ascending list of {!Authz_types.Effect.to_string} labels inside
    the Runtime's [self_effects]. A non-Admin cannot delegate
    [manage_operator_keeper] ([403]). When [expires_at_ms] is an integer it
    must be strictly after [now]. Answers [200 {"grant_id": "..."}], [400] for
    an invalid id/body/grantee-kind/effects, [403] for Player or
    [manage_operator_keeper] by a non-Admin, [404] for an unknown/unowned
    Runtime or unknown/inactive grantee, or [409] when the grantee already
    holds an active grant on [runtime_id]. *)
val issue
  :  Login_routes.t
  -> Authz_browser_request.request
  -> runtime_id:string
  -> body:string
  -> Login_routes.answer

(** [DELETE /api/v1/auth/runtimes/<runtime_id>/grants/<grant_id>]. Answers
    [204] on success, [400] for an invalid id, [403] for a Player guest, [404]
    when [runtime_id] is not owned by the caller or [grant_id] does not belong
    to [runtime_id], or [409] when the grant is already revoked. *)
val revoke
  :  Login_routes.t
  -> Authz_browser_request.request
  -> runtime_id:string
  -> grant_id:string
  -> Login_routes.answer
