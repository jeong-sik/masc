(* Answers the routes through which the owner of a Keeper lets
   Slack people and channels talk to it without a masc account, sees them,
   ends that, and takes a code a Slack person sends to become a guest. *)

(** The Slack guests of a Keeper, from the browser (user decision
    2026-12-14), all at [/api/v1/auth/keepers/slack-guests] ({!path}):
    - [GET ?keeper=<engine name>]: {!list}.
    - [POST]: {!grant}.
    - [DELETE <grant id>?keeper=<engine name>] under {!entry_prefix}:
      {!revoke}.
    - [POST] at [/api/v1/auth/keepers/slack-guest-codes] ({!code_path}):
      {!code} (user decision 2026-12-18).

    Each acts through a browser session ({!Login_routes.acting_reading}); a
    PAT or another credential does not reach them. The [POST]s and the
    [DELETE] change something, so they come from this origin with the CSRF
    token of the session, as every route of a session does. Each first asks
    [may_change] whether the person of the session may change the Keeper,
    and answers 403 when not, whether the Keeper is there or not. The state
    judges the record again inside the zone ({!Authz_slack_guest_state}).

    Like {!Login_routes}, this module holds no HTTP type. *)

(** Where a Keeper meets Slack now, so that its owner picks a guest channel
    by its name, not by its id. It is what the process sees when the list is
    read, not a record: it is read outside the authorization snapshot, and
    a grant parses the ids it is given again. *)
type reach =
  | Reached of
      { team_id : Authz_types.Slack_team_id.t
          (** The workspace of the Slack app that reaches the Keeper. *)
      ; channels : (Authz_types.Slack_channel_id.t * string) list
          (** The channels that app's bot is in and the Keeper may name, with
              their names, in the order to show them. *)
      }
  | Not_reached  (** No Slack app reaches the Keeper now. *)
  | Unreadable
      (** How the Keeper reaches Slack could not be read, or an id in it did
          not parse. Why names a path of the server (issue #50018), so the
          server logs it and the answer does not carry it. *)

(** Why the Keeper's guest path could not be opened, so no guest is let in
    (RFC connector-requests-and-human-approval §3.9). *)
type path_refusal =
  | Not_the_granter  (** The person may not let guests in to the Keeper. *)
  | Patches_refused
      (** No patch wires the path, and a patch that was refused may hold it. *)
  | Patch_not_saved
      (** Why can name a path of the server (issue #50018), so the server logs
          it and the answer does not carry it. *)

val path_refusal_to_string : path_refusal -> string

type guest =
  { keeper_name : string
  ; grant_id : Authz_types.Slack_guest_grant_id.t
  ; sender_team_id : string
  ; user_id : string
  }

(** What the routes share. [may_change state signed_in keeper] says whether
    the person of [signed_in] may change the Keeper of engine name [keeper] in
    [state]: the server judges it with [Keeper_access.check] for that browser
    session at [Private_mutate], which admits the owner of a Person Keeper and
    an Admin on an Operator Keeper. [codes] holds the guest codes {!code}
    issues, the same store the Slack gateway redeems from. [reach keeper]
    says where the Keeper of engine name [keeper] meets Slack now; {!list}
    asks it only after [may_change] let the person in.
    [open_path ~author keeper] sees that a patch wires the Keeper's guest
    path, and makes one when none does. {!grant} and {!code} ask it after
    [may_change] and before they write anything.

    The last two are the names of person guests (RFC
    connector-requests-and-human-approval §3.5). A name is no part
    of a grant: the person changes it in Slack. [guest_name guest] is
    the name kept for that grant and installation, [None] when none was seen, and {!list} asks it
    for each person it lists. [learn_guest_name guest] asks
    Slack for the name and keeps it, and answers for its own failures: only a
    cancellation rises. {!grant} calls it once a person's grant is written,
    and answers the same whatever comes of it. *)
type t =
  { login : Login_routes.t
  ; may_change :
      Authz_state.t -> Authz_browser_session.signed_in -> Authz_types.Engine_name.t -> bool
  ; installation : Authz_types.Engine_name.t -> Oidc_login_transaction.Slack_link.installation option
  ; codes : Slack_guest_codes.store
  ; reach : Authz_types.Engine_name.t -> reach
  ; open_path :
      author:Authz_types.User_id.t
      -> Authz_types.Engine_name.t
      -> (unit, path_refusal) result
  ; guest_name : guest -> string option
  ; learn_guest_name : guest -> unit
  }

(** ["/api/v1/auth/keepers/slack-guests"]. *)
val path : string

(** {!path} and ["/"]: a grant id follows it. *)
val entry_prefix : string

(** ["/api/v1/auth/keepers/slack-guest-codes"]. *)
val code_path : string

(** [query] holds [keeper] once and nothing else. The answer is a 200
    [{"grants": [...]}]: each live grant of the Keeper as
    [{"grant_id", "kind": "person", "team_id", "slack_user_id",
    "display_name", "revocation_pending"}] or
    [{"grant_id", "kind": "channel", "team_id", "channel_id",
    "revocation_pending"}], in the order of their ids, from the trusted
    snapshot that judged the session. A person has ["display_name"] only when
    a name was seen for the id. A grant whose revocation was given up
    before it reached the log is live and listed, with
    ["revocation_pending": true]: it lets nobody in, and revoking it again
    closes the block (design 8.3). Every other grant has [false].

    The answer also holds ["reach"], the Keeper's {!reach}:
    [{"state": "reached", "team_id", "channels": [{"channel_id", "name"}]}],
    [{"state": "not_reached"}] or [{"state": "unreadable"}]. Another
    query is a 400. *)
val list
  :  t
  -> Authz_browser_request.request
  -> query:(string * string) list
  -> Login_routes.answer

(** [body] is
    [{"keeper": ..., "kind": "person", "team_id": ..., "slack_user_id": ...}]
    or [{"keeper": ..., "kind": "channel", "team_id": ..., "channel_id": ...}],
    with these members in this order, each a string. The answer is a 200
    [{"grant_id": ...}], a 409 when the Keeper has a live grant of the same
    guest, or a JSON [{"error": ...}]: a 400 for a body that does not parse,
    a 403 for a Keeper the person may not change, a 503 when the zone cannot
    be trusted. When the Keeper's guest path cannot be opened nothing is
    granted: a 409 with [{"error": ..., "code": "guest_path_patches_refused"}]
    for {!Patches_refused}, and a 500 for {!Patch_not_saved}. *)
val grant : t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** [grant_id] is the rest of the path after {!entry_prefix}, and [query]
    holds [keeper] once and nothing else; the body is not read. The answer is
    a 204, a 400 for a grant id or a query that does not parse, a 404 for an
    id that names no live grant of that Keeper (a grant of another Keeper gets
    the same 404), or a JSON [{"error": ...}]. *)
val revoke
  :  t
  -> Authz_browser_request.request
  -> grant_id:string
  -> query:(string * string) list
  -> Login_routes.answer

(** [body] is [{"keeper": ...}], a string. Gives the person of the session a
    one-time guest code of that Keeper ({!Slack_guest_codes.issue}), to hand
    to a Slack person who then sends it to the Keeper's app by direct
    message: a 200 [{"code": ..., "expires_at_ms": ...}] that no cache keeps.
    A 400 for a body that does not parse, and a 403 for a Keeper the person
    may not change, whether the Keeper is there or not. A Keeper whose guest
    path cannot be opened gives no code, with the answers of {!grant}. *)
val code : t -> Authz_browser_request.request -> body:string -> Login_routes.answer
