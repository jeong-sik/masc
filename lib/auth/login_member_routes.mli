(* An Admin's browser reads through this route who the
   people of the installation are, which identity each is bound to, and who is
   an Admin. *)

(** What the member routes answer (plan L2d & lifecycle routes):
    - [GET /api/v1/auth/members] lists the people of the installation for an
      Admin ({!list}). The request is a read ({!Authz_browser_request.Safe}),
      so it needs no CSRF token.
    - [POST /api/v1/auth/members/<id>/disable] disables a principal ({!disable}).
    - [POST /api/v1/auth/members/<id>/enable] re-enables a disabled principal
      ({!enable}).
    - [POST /api/v1/auth/members/<id>/grant-admin] gives a Member the Admin
      assignment ({!grant_admin}).
    - [POST /api/v1/auth/members/<id>/revoke-admin] revokes an Admin assignment
      with a required closed-sum cause ({!revoke_admin}).
    - [DELETE /api/v1/auth/members/<id>] deletes a principal ({!delete}).

    The five mutations require an active, non-held Admin browser session on the
    same origin with a valid CSRF token ({!Login_routes.acting_reading} plus
    the writer zone commit). Every answer carries [cache-control: no-store]; a
    refusal is JSON [{"error": ...}].

    Like {!Login_routes}, this module holds no HTTP type. *)

(** [/api/v1/auth/members]. *)
val path : string

(** A 200 [{"members": [...]}], one object per principal in the order of the
    user ids. A deleted principal is not listed. A member has [user_id],
    [identity] (the identity it is bound to, in the body shape of
    {!Login_allowlist_routes.register}), [role] (["admin"] while an Admin
    assignment is in force, which a disabled Admin keeps, or ["member"]),
    [status] (["active"] or ["disabled"]) and [held]: the reductions of the
    principal that the log did not record and the external store holds
    (design 8.3), by the label of their change in the store, sorted, each
    once: ["revoke"] (the end of an Admin assignment), ["disable"],
    ["delete"], ["policy_revoke"] (the attachment of a permission set). While
    [held] is not empty the principal does not act, whatever [status] says
    ({!Authz_state.revocation}). The same reduction made again closes the holds
    of its own change only. A principal that is not an Admin gets a 403. *)
val list : Login_routes.t -> Authz_browser_request.request -> Login_routes.answer

(** What a row of {!list} says of who a person is: [user_id], [identity] and
    [role]. {!Login_credential_routes.list} names people with it too. *)
val named
  :  Authz_state.t
  -> Authz_types.User_id.t * Authz_principal_state.principal
  -> ((string * Yojson.Safe.t) list, Authz_body.error) result

(** [POST /api/v1/auth/members/<id>/disable]. Commits
    {!Authz_principal_event.Disabled}, which also ends the open sessions and
    PATs of the principal. Answers 200
    [{"user_id": ..., "status": "disabled"}], 400 on an invalid [user_id],
    401/403 on authentication, CSRF, origin, or non-Admin refusal, 404 when
    the principal does not exist, 409 when already disabled or when disabling
    would leave no active Admin, and 503 when the zone is unavailable. *)
val disable
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> Login_routes.answer

(** [POST /api/v1/auth/members/<id>/enable]. Commits
    {!Authz_principal_event.Enabled}. The principal signs in again and issues
    new PATs. Answers 200
    [{"user_id": ..., "status": "active"}], 400 on an invalid [user_id],
    401/403 on authentication, CSRF, origin, or non-Admin refusal, 404 when
    the principal does not exist, 409 when the principal is not disabled, and
    503 when the zone is unavailable. *)
val enable
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> Login_routes.answer

(** [POST /api/v1/auth/members/<id>/grant-admin]. Commits
    {!Authz_admin_event.Granted}; the body is not read, as for {!disable}.
    Answers 200 [{"user_id": ..., "role": "admin"}], 400 on an invalid
    [user_id], 401/403 on authentication, CSRF, origin, or non-Admin refusal,
    404 when the principal does not exist, 409 when the principal is disabled,
    held by a revocation the store gave up, or an Admin already, and 503 when
    the zone is unavailable. *)
val grant_admin
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> Login_routes.answer

(** [POST /api/v1/auth/members/<id>/revoke-admin]. Parses [body] strictly as
    [{"cause": "security_incident"}] or [{"cause": "operational"}] with no
    default or extra fields, and commits {!Authz_admin_event.Revoked}. Answers
    200 [{"user_id": ..., "role": "member", "cause": ...}], 400 on an invalid
    [user_id] or body, 401/403 on authentication, CSRF, origin, or non-Admin
    refusal, 409 when the principal has no Admin assignment or is the last
    active Admin, and 503 when the zone is unavailable. *)
val revoke_admin
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> body:string
  -> Login_routes.answer

(** [DELETE /api/v1/auth/members/<id>]. Commits
    {!Authz_principal_event.Deleted} with the principal's bound identity.
    Answers 204 with an empty body on success, 400 on an invalid [user_id],
    401/403 on authentication, CSRF, origin, or non-Admin refusal, 404 when
    the principal does not exist, 409 when deleting would leave no active
    Admin or the bound identity changed concurrently, and 503 when the zone
    is unavailable. *)
val delete
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> Login_routes.answer

(** [GET /api/v1/auth/members/<id>/access], for an Admin: what one person may
    do now, read from the same state and the same checks a request meets.
    Answers 200 with [user_id], [role], [status], [held] (as {!list}), [acts]
    ([true] while the person is active and holds no reduction, the only state
    in which they act at all), [permission_set] ([null] when no permission set
    is attached, or an object with [permission_set_id], [name], [applied] —
    [true] while the stored role is Member and [false] when held dormantly on
    an Admin — and [narrowed_permissions], the role permissions cut by the set),
    [permissions] (every permission of the catalog in declaration order, each
    with [held] from {!Auth.check_permission} and [tools], the names of the
    catalog tools that need it, sorted), [runtimes] (the Runtimes the person
    owns, with the effects of their Self grant), [keepers] (the Keepers the
    person owns, with the Runtime of the latest assignment or [null]) and
    [open_pats] (the PATs neither revoked nor past their deadline). With
    [~tool], the answer adds [tool]: [answer] is ["allowed"], ["outside_role"],
    ["outside_permission_set"] (with [permission_set_name]), ["unregistered"]
    or ["not_acting"], from {!Auth.tool_access}, with the [permission] the tool
    needs or [null]. A PAT can narrow an allowed tool further; the answer is
    the one a browser session of the person gets. 400 on an invalid [user_id],
    404 when no such person, 401/403 as {!list}. *)
val access
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> tool:string option
  -> Login_routes.answer
