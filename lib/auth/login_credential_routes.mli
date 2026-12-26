(* An Admin sees every session and token that acts, and who from
   outside a Keeper answers, and ends all of one person's, through these
   routes. *)

(** What the Admin's routes over everybody's credentials answer (RFC
    a-person-sees-and-ends-where-they-are-signed-in, section 3).

    Every request acts through a browser session ({!Login_routes.acting}) of a
    person who is an active Admin; anybody else gets a 403. An Admin ends what
    is somebody else's and issues nothing for them. One session, one PAT or one
    Slack guest of an Operator Keeper is ended through
    {!Login_session_routes.end_one}, {!Login_pat_routes.revoke} and
    {!Slack_guest_routes.revoke}. *)

(** [/api/v1/auth/credentials]. *)
val path : string

(** What acts now, of the trusted snapshot that judged the session:
    [{"recorded_since_ms", "people", "sessions", "pats", "service_credentials",
    "player_credentials", "slack_guests"}]. One whose end was given up before it
    reached the log is there too, with the [status] that says so
    ({!Login_credential_answers.status_of_active}). Nothing of a person is there
    when it is their stop that was given up: the members say it
    ({!Login_member_routes.list}).

    [people] is everybody who acts now, in the order of their ids, as
    [{"user_id", "identity", "role"}] with the values of
    {!Login_member_routes.list}. A session and a PAT are shown as
    {!Login_credential_answers} shows them, with the [user_id] of their person,
    who is one of [people]. A Service credential is
    [{"credential_id", "service_id", "issued_at_ms", "status",
    "last_used_at_ms", "client"}] and a player credential [{"credential_id",
    "player_name", "issued_at_ms", "expires_at_ms", "status",
    "last_used_at_ms", "client"}].

    A Slack guest ({!Authz_slack_guest.guests}) of an Operator Keeper is
    [{"grant_id", "keeper", "let_in_by", "let_in_at_ms", "status"}]: the engine
    name of the Keeper, and the [user_id] of whoever let them in and when. The
    guests of a person's Keeper are one row [{"keeper", "owner", "guests": n}],
    how many are let in now, and none when nobody is: they are its owner's to
    end. No row holds a Slack id or a Slack name. *)
val list : Login_routes.t -> Authz_browser_request.request -> Login_routes.answer

(** Ends every active session of the person [user_id] and then every PAT, who
    stays a member and can sign in again: a 200
    [{"user_id", "ended_sessions": n, "ended_pats": m}]. A session that it ended
    leaves no PAT behind, not even one that it issued meanwhile. For an Admin
    who names themselves the answer also takes the cookie from the browser. An
    id that is not one is a 400, and one that names no person a 404. A session
    or a PAT that is not ended stops it, and the [error] comes with the two
    counts before it: a 403 once the Admin has lost the role, and a 503 when the
    store or the log takes no record. *)
val end_all_of
  :  Login_routes.t
  -> Authz_browser_request.request
  -> user_id:string
  -> Login_routes.answer
