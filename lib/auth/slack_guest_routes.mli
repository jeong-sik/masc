(** Browser sessions with Keeper management rights can read their ownership
    state. Only the active OAuth owner lists guests, issues and withdraws invitations and
    revokes grants. The gateway accepts invitations exclusively in DMs. *)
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

type t =
  { login : Login_routes.t
  ; may_change :
      Authz_state.t -> Authz_browser_session.signed_in -> Authz_types.Engine_name.t -> bool
  ; installation : Authz_types.Engine_name.t -> Oidc_login_transaction.Slack_link.installation option
  ; codes : Slack_guest_codes.store
  ; open_path :
      author:Authz_types.User_id.t
      -> Authz_types.Engine_name.t
      -> (unit, path_refusal) result
  ; guest_name : guest -> string option
  }

(** ["/api/v1/auth/keepers/slack-guests"]. *)
val path : string

(** {!path} and ["/"]: a grant id follows it. *)
val entry_prefix : string

(** ["/api/v1/auth/keepers/slack-guest-codes"]. *)
val code_path : string

val code_entry_prefix : string
(** {!code_path} followed by a slash and a public invitation ID. *)

val withdraw :
  t -> Authz_browser_request.request -> invitation_id:string ->
  query:(string * string) list -> Login_routes.answer
(** Withdraw one unused invitation for the signed-in owner. The browser
    sends an opaque reference and the Keeper name. The one-time code
    never appears in a route path. *)

(** GET of one Keeper returns [owner]. An unregistered, another or suspended
    owner sees no grants. For an active link, [disconnected], [app_changed]
    and [workspace_changed] allow withdrawal and revocation, but only [active]
    allows issue. The list includes the registration's code grants, including held
    revocations, and unused invitation references. No Slack IDs or
    invitation data are disclosed to another manager. *)
val list
  :  t
  -> Authz_browser_request.request
  -> query:(string * string) list
  -> Login_routes.answer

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
    message: a 200 [{"code": ..., "invitation_id": ..., "issued_at_ms": ..., "expires_at_ms": ...}] that no cache keeps.
    A 400 for a body that does not parse, and a 403 for a Keeper the person
    may not change, whether the Keeper is there or not. Only an authenticated
    owner with a matching installation may open the guest path. A refusal
    prevents issue. The registration must still match after the path opens.

    On HTTP 500, [code] names a confirmed refusal before issuance only for
    [guest_path_patch_not_saved] and [guest_invitation_reference_failed].
    Without a receipt, read the list before making another invitation. *)
val code : t -> Authz_browser_request.request -> body:string -> Login_routes.answer
