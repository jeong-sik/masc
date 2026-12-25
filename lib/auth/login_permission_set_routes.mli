(* An Admin's browser reads and writes permission sets and member attachments
   through these routes. *)

(** What the permission set Admin routes answer
    (RFC a-person-is-narrowed-inside-their-role, L2):
    - [GET /api/v1/auth/permission-sets] lists existing permission sets and
      their holders, and the names a set can be made of;
    - [POST /api/v1/auth/permission-sets] creates a permission set;
    - [PUT /api/v1/auth/permission-sets/<id>] revises an existing permission
      set;
    - [DELETE /api/v1/auth/permission-sets/<id>] deletes an unheld permission
      set;
    - [POST /api/v1/auth/members/<id>/permission-set] attaches a permission
      set to a Member;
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

(** [GET /api/v1/auth/permission-sets]. A 200
    [{"permission_sets": [...], "member_permissions": [...], "effects": [...]}].
    [member_permissions] is every permission the Member role holds and
    [effects] is every effect a scope can name, both as the labels {!create}
    takes and [effects] in the ascending order it asks for. [permission_sets]
    has one object per existing permission set in the order of the ids. Each entry
    carries [permission_set_id], [name], [permissions] (canonical
    {!Masc_domain.permission_to_string} labels), [scope]
    ([{"runtimes": ..., "allowed_effects": ...}]), [holders] (the user ids of
    non-deleted principals holding the set), [revocation_pending] (whether a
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
    is a 409 (RFC §8 Q6), and success is a 204. *)
val delete
  :  Login_routes.t
  -> Authz_browser_request.request
  -> permission_set_id:string
  -> Login_routes.answer

(** [POST /api/v1/auth/members/<id>/permission-set]. [body] is
    [{"permission_set_id": "..."}]. An invalid [user_id] or body is a 400, an
    unknown principal or permission set is a 404, an Admin, a Player, or a
    Member who already holds a set is a 409, and success is a 204. *)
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
