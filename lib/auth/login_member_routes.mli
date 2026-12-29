(* An Admin's browser reads through these routes who the
   people of the installation are, which identity each is bound to, who is an
   Admin, who let each in, and what each may do and holds. Every person's
   browser reads the last for that person. *)

(** What the member routes answer (plan L2d & lifecycle routes):
    - [GET /api/v1/auth/members] lists the people of the installation for an
      Admin ({!list}). The request is a read ({!Authz_browser_request.Safe}),
      so it needs no CSRF token.
    - [GET /api/v1/auth/members/<id>/access] says what one person may do and
      holds, for an Admin ({!access}), and [GET /api/v1/auth/access] says the
      same of the person who asks ({!own_access}). Both are reads too.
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

(** [/api/v1/auth/access]. *)
val own_access_path : string

(** A 200 [{"recorded_since_ms": ..., "members": [...]}], one object per
    principal in the order of the user ids. A deleted principal is not listed.
    A member has [user_id], [identity] (the identity it is bound to, in the body
    shape of {!Login_allowlist_routes.register}), [role] (["admin"] while an Admin
    assignment is in force, which a disabled Admin keeps, ["player"], or ["member"]),
    [status] (["active"] or ["disabled"]) and [held]: the reductions of the
    principal that the log did not record and the external store holds
    (design 8.3), by the label of their change in the store, sorted, each
    once: ["revoke"] (the end of an Admin assignment), ["disable"],
    ["delete"], ["policy_revoke"] (the attachment of a permission set). While
    [held] is not empty the principal does not act, whatever [status] says
    ({!Authz_state.revocation}). The same reduction made again closes the holds
    of its own change only.

    A member also has [joined_at_ms], the time of their admission,
    [joined_through], what the admission spent:
    [{"kind": "invitation", "invite_id": ...}] or
    [{"kind": "allowlist", "registration_id": ...}], and [let_in_by], the user
    id of the Admin who wrote that invitation or entry, or [null] for the local
    operator. The id stays when that Admin is gone. [last_used_at_ms] is the
    newest use of a session or a PAT of the person that {!Authz_credential_use}
    knows, and [null] when it knows none. It records since [recorded_since_ms]
    ({!Login_credential_answers.recorded_since}) and forgets a sign-in that
    ended, so [null] does not say that the person never came.

    A principal that is not an Admin gets a 403. *)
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

(** The permissions of [role] that the narrowing cuts, by name in the order of
    the role. Empty for {!Auth.Unnarrowed}. *)
val narrowed_permissions
  :  role:Masc_domain.agent_role
  -> Auth.permission_narrowing
  -> string list

(** [GET /api/v1/auth/members/<id>/access], for an Admin: what one person may
    do and holds now, read from the same state and the same checks a request
    meets. No member holds a key, a path or a Slack id. Answers 200 with these
    members, in this order:
    - [user_id], [role], [status], [held]: as {!list}.
    - [acts]: [true] while the person is active and holds no reduction, the only
      state in which they act at all.
    - [permission_set]: [null] when no permission set is attached, or an object
      with [permission_set_id], [name], [applied] ([true] while the stored role
      is Member, and [false] when an Admin holds it dormantly) and
      [narrowed_permissions], the role permissions cut by the set.
    - [world_access]: {!World_access.for_browser} for the person's current
      role, standing and applied set.
    - [permissions]: every permission of the catalog in declaration order, each
      with [held] from {!Auth.check_permission} and [tools], the names of the
      catalog tools that need it, sorted.
    - [runtimes]: the Runtimes the person owns, each with [runtime_id],
      [provider_account_id], [effects] and [lent_to]. [effects] is what a turn
      of the person can spend on it: the effects of their Self grant inside the
      scope of an applied permission set. It is empty while nothing spends the
      provider account ({!Authz_provider_account.availability}) and while a
      revision of the set that was given up stops every turn. A Runtime that
      the set leaves out also has [outside_permission_set], [true]; no other
      Runtime has that member. [lent_to] lists the loans in force:
      [grant_id], [user_id] of who borrows, the [effects] that were lent, and
      [expires_at_ms], or [null] for a loan without an end.
    - [borrowed_runtimes]: the Runtimes that others lend the person, each with
      [runtime_id], [lender], [effects] and [outside_permission_set] as above,
      and [expires_at_ms]. A lender who does not act lends nothing.
    - [provider_accounts]: the model accounts the person owns, each with
      [provider_account_id], [kind] (["login"] or ["key"]), [integration_id] and
      [removal]: [null], ["begun"], ["start_given_up"], or the stage that is
      still on the server, ["key_not_removed"] or ["home_not_removed"]
      ({!Authz_state.account_removal}). An account whose removal went through is
      not listed.
    - [keepers]: the Keepers the person owns, with the Runtime of the latest
      assignment or [null].
    - [open_pats]: how many PATs are neither revoked nor past their deadline.
    - [slack_accounts]: how many Slack accounts act as the person.
    - [slack_guests]: [{"keeper": ..., "guests": <count>}] for each Keeper that
      lets Slack guests in on the registration of this person
      ({!Authz_state.slack_owner}), so that they stop with the person. That is a
      Keeper of theirs, or an Operator Keeper whose Slack app they registered as
      an Admin.
    - [open_invitations], [open_registrations]: how many invitations and
      allowlist entries of theirs still let somebody in.
    - [patches]: the ids that [~patches] gives for the person, or [null] when it
      does not know them all. The patches are files that this library does not
      read.
    - [tool], only with [~tool]: its [name]; [answer], which is ["allowed"],
      ["outside_role"], ["outside_permission_set"] (with [permission_set_name]),
      ["unregistered"] or ["not_acting"], from {!Auth.tool_access}; the
      [permission] the tool needs or [null]; and [keeper], what the tool asks of
      the Keeper that a call is for ({!Tool_catalog.keeper_column}). A PAT can
      narrow an allowed tool further; the answer is the one a browser session of
      the person gets.

    [keeper] is ["none"] for a tool that touches no Keeper; ["own_keeper"],
    ["own_or_operator_keeper"], ["any_keeper"] or
    ["operator_keeper_admin_session"] for a tool that only those Keepers are open
    to, the last of them to an Admin session alone; ["readable_keeper"] for a
    tool that shows what the person may read; ["resolved_keeper"] for a tool
    that finds the Keeper by another argument and judges it then; and [null] for
    a name whose row says nothing of Keepers. So ["allowed"] is a plain yes only
    beside ["none"].

    What a person who does not act holds is still here: their permissions,
    Runtimes and loans are what they have again once they act. The members that
    count who gets in now, [slack_accounts], [slack_guests] and
    [open_invitations], are 0 or empty for them.

    400 on an invalid [user_id], 404 when no such person, 401/403 as {!list}.
    [~patches] is called only for a 200. *)
val access
  :  Login_routes.t
  -> Authz_browser_request.request
  -> patches:(Authz_types.User_id.t -> string list option)
  -> user_id:string
  -> tool:string option
  -> Login_routes.answer

(** [GET /api/v1/auth/access], for any person with a browser session: the
    answer of {!access} about themselves. A PAT does not read it. 401 without a
    session, and 403 when [expected_user] names somebody else
    ({!Login_routes.require_expected_user}). *)
val own_access
  :  ?expected_user:Login_routes.expected_user
  -> Login_routes.t
  -> Authz_browser_request.request
  -> patches:(Authz_types.User_id.t -> string list option)
  -> tool:string option
  -> Login_routes.answer
