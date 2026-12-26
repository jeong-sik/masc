(* A person sees where they are signed in and ends it
   through these routes. *)

(** What the session routes answer (RFC
    a-person-sees-and-ends-where-they-are-signed-in, section 3).

    Every request acts through a browser session ({!Login_routes.acting}), of
    any role. The requests that end something come from this origin with the
    CSRF token of the session. The person of the session writes each record,
    and an ended session keeps its id. Every answer is JSON with
    [cache-control: no-store]; a refusal is [{"error": ...}].

    Like {!Login_routes}, this module holds no HTTP type. *)

(** [/api/v1/auth/sessions]. A session is at [<path>/<id>]. *)
val path : string

(** [<path>/end-others]. *)
val end_others_path : string

(** The active sessions of the person of the session, newest first:
    [{"recorded_since_ms": ..., "sessions": [...]}], each as
    {!Login_credential_answers.session} shows it. They come from the trusted
    snapshot that judged the session. [expected_user] is as in
    {!Login_pat_routes.list}. *)
val list
  :  ?expected_user:Login_routes.expected_user
  -> Login_routes.t
  -> Authz_browser_request.request
  -> Login_routes.answer

(** Ends the session with the id [session_id]: a 204, which also takes the
    cookie from the browser when it is the session of the request. An Admin
    ends the session of anybody. An id that is not one is a 400, one that names
    no session is a 404, and an ended session is a 409. For everybody but an
    Admin the session of another person is the same 404 as an id that names
    nothing. *)
val end_one
  :  Login_routes.t
  -> Authz_browser_request.request
  -> session_id:string
  -> Login_routes.answer

(** Ends the active sessions of the person of the session but the one of the
    request: a 200 [{"ended": n}]. A session that is not ended for a reason of
    the store or the log stops it, and the [error] comes with the [ended] before
    it. *)
val end_others : Login_routes.t -> Authz_browser_request.request -> Login_routes.answer
