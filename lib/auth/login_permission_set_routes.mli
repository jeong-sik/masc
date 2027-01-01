(* An Admin's browser reads and writes permission sets and member attachments
   through these routes. *)

(** What the permission set Admin routes answer
    (RFC a-person-is-narrowed-inside-their-role, L2):
    - [GET /api/v1/auth/permission-sets] lists existing permission sets, their
      holders and who can still join with them, and the names a set can be made
      of;
    - [POST /api/v1/auth/permission-sets] creates a permission set;
    - [PUT /api/v1/auth/permission-sets/<id>] revises an existing permission
      set;
    - [DELETE /api/v1/auth/permission-sets/<id>] deletes a permission set that
      nobody holds and nobody can still join with;
    - [POST /api/v1/auth/members/<id>/permission-set] attaches a permission
      set to a Member, in the place of the one they hold;
    - [DELETE /api/v1/auth/members/<id>/permission-set] detaches the
      permission set held by a principal.

    Every write acts through an active Admin's browser session
    ({!Login_routes.acting_reading}), so it must come from this origin with
    the CSRF token of the session. Every answer carries
    [cache-control: no-store]; a refusal is JSON [{"error": ...}].

    Per RFC §8 Q4, a permission set always keeps every channel and the Admin
    API neither accepts nor returns a [channels] field in [scope].

    When a write returns [503] because the writer zone could not confirm
    durability (for instance [Record_not_appended] or [Answer_not_written]),
    callers should re-read {!list} ([GET /api/v1/auth/permission-sets]) to
    observe whether the record landed before retrying; retrying a {!create}
    (with the same name) or {!attach_member} that already landed returns
    [409].

    Like {!Login_routes}, this module holds no HTTP type, and the routes are
    registered at boot ({!Server_login_http.add_routes}). *)

(** [/api/v1/auth/permission-sets], the path of the collection. An entry is at
    [<path>/<permission_set_id>]. *)
val path : string

(** The status of a refusal of {!Authz_permission_set_state}: 403 for an author
    who is not an Admin that acts, 404 for a set or a person that is not there,
    and 409 for a set or a person that is there and does not take the change.
    The routes that let somebody in with a set answer with it too
    ({!Login_invite_routes}, {!Login_allowlist_routes}). *)
val permission_set_status : Authz_permission_set_state.refusal -> Login_routes.status

(** The permission set that an invitation or an allowlist entry names, as their
    lists show it: [null], or [{"permission_set_id": ..., "name": ...}] with a
    [name] that is [null] when the set was deleted since. *)
val named : Authz_state.t -> Authz_types.Permission_set_id.t option -> Yojson.Safe.t

(** [GET /api/v1/auth/permission-sets]. A 200
    [{"permission_sets": [...], "world_access": {...}, "member_permissions": [...], "effects": [...], "read_only": ...}].
    The collection's [world_access] previews {!World_access.for_browser}
    for an active [member] without a set and an [admin]. Each set's
    [world_access] previews an active Member holding that set as of this
    read. These answers do not reserve permissions for a later sign-in.
    [member_permissions] is every permission the Member role holds and
    [effects] is every effect a scope can name, both as the labels {!create}
    takes and [effects] in the ascending order it asks for. [read_only]
    names the [permission] and [effect] for the read-only preset from
    these two lists, or is [null] when the role cannot read state. The
    preset leaves the chosen runtime selection alone. [permission_sets]
    has one object per existing permission set in the order of the ids. Each entry
    carries [permission_set_id], [name], [permissions] (canonical
    {!Masc_domain.permission_to_string} labels), [scope]
    ([{"runtimes": ..., "allowed_effects": ...}]), [holders] (the user ids of
    non-deleted principals holding the set), [open_invitations] and
    [open_registrations] (how many invitations and allowlist entries name the
    set and can still let somebody in: while there is one, or a holder, the set
    is not deleted), [revocation_pending] (whether a
    revision was given up before it reached the log: until the set is revised
    again it keeps none of its [permissions] and no Keeper turn runs under
    it), [created_at_ms], and [revised_at_ms]. The request is a safe read
    ({!Login_routes.admin_reading}), so it needs no CSRF token. A principal
    that is not an active Admin gets a 403. *)
val list : Login_routes.t -> Authz_browser_request.request -> Login_routes.answer

(** [POST /api/v1/auth/permission-sets]. [body] is
    [{"name": ..., "permissions": [...], "scope": {"runtimes": ..., "allowed_effects": ...}}]
    with these members in this order. [permissions] is a list of distinct
    {!Masc_domain.permission_to_string} labels (canonicalized on write).
    [runtimes] and [allowed_effects] are ["all"] or strictly ascending lists
    of ids/labels ({!Authz_scope_body}); a [channels] member is refused with
    400. The answer is a 200 [{"permission_set_id": ...}], a 403 for a
    non-Admin, or a 409 when another existing set already holds the name. *)
val create : Login_routes.t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** [PUT /api/v1/auth/permission-sets/<id>]. Takes the same JSON [body] as
    {!create}. No optimistic concurrency token is carried, so concurrent
    revisions by Admins follow last-writer-wins semantics. An invalid id or
    body is a 400, an unknown set is a 404, a taken name is a 409, and
    success is a 204. *)
val revise
  :  Login_routes.t
  -> Authz_browser_request.request
  -> permission_set_id:string
  -> body:string
  -> Login_routes.answer

(** [DELETE /api/v1/auth/permission-sets/<id>]. An invalid id is a 400, an
    unknown set is a 404, a set still held by an active or disabled principal
    is a 409 (RFC §8 Q6), and so is one that an open invitation or allowlist
    entry names: the answer lists their ids, and the set is deleted once they
    are revoked or removed. Success is a 204. *)
val delete
  :  Login_routes.t
  -> Authz_browser_request.request
  -> permission_set_id:string
  -> Login_routes.answer

(** [POST /api/v1/auth/members/<id>/permission-set]. [body] is
    [{"permission_set_id": "..."}]. A Member who holds another set holds this
    one instead from the one record on, and has the whole role at no time in
    between. An invalid [user_id] or body is a 400, an unknown principal or
    permission set is a 404, an Admin, a Player, or a Member who holds this very
    set is a 409 ({!Authz_permission_set.attach}), and success is a 204. *)
val attach_member
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> body:string
  -> Login_routes.answer

(** [DELETE /api/v1/auth/members/<id>/permission-set]. An invalid [user_id] is
    a 400, a principal holding no permission set (or absent) is a 404, and
    success is a 204. *)
val detach_member
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> Login_routes.answer
