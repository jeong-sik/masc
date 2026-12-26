(** The access changes of the authorization log, for an Admin (RFC
    access-changes-are-read-from-the-log).

    [GET /api/v1/auth/changes] answers the changes that the zone keeps in its
    ring ({!Authz_change_view}), newest first. It is a read: no body and no
    CSRF token. The Admin gate is the one of the member list
    ({!Login_routes.admin_reading_snapshot}), so the session, the role, the
    head and the changes all come from the one snapshot that judged the
    request.

    {b Query.} [before] is a [seq]: only changes below it. [limit] is 1 to
    {!max_limit}, {!default_limit} when it is not given. A key that is not one
    of the two, a key given twice, and a value that is not a plain number in
    range are a 400: no value is read as another one.

    {b Answer.} [{"changes": [...], "head": {"seq": n, "hash": "8 hex"},
    "more": bool, "older": bool}]. [head] is the head of the chain of the
    snapshot; [hash] is its first {!head_hash_chars} characters. [more] says that
    the ring holds changes older than the last one of the page. [older] says
    that the ring let changes go, so older ones are only in the log file.
    A change is [{"seq", "at_ms", "author": {"kind", ...}, "change": {"kind",
    ...}}]. No digest, token or secret is in one: {!Authz_change_view.change}
    has no place for it. An invitation and an allowlist entry that name a
    permission set have it as [permission_set_id], the last member; the others
    have no such member.

    {b Refusals.} The refusals of the Admin gate (401, 403, and 503 for a zone
    that cannot be trusted, which includes a stopped log). 400 for the query.
    503 when this process opened its zone without a ring. *)

val path : string

(** The largest [limit]. *)
val max_limit : int

(** The [limit] of a request that gives none. *)
val default_limit : int

(** How many characters of the head hash the answer shows. *)
val head_hash_chars : int

(** [query] is the query of the request as name and value pairs. *)
val list
  :  Login_routes.t
  -> Authz_browser_request.request
  -> query:(string * string) list
  -> Login_routes.answer
