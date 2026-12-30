(** Browser sessions with Keeper management rights can read their ownership
    state and revoke grants. Only the active owner lists guests, and issues and
    withdraws invitations. The gateway accepts invitations exclusively in DMs. *)
type path_refusal =
  | Not_the_granter  (** The person may not let guests in to the Keeper. *)
  | Patches_refused
      (** No patch wires the path, and a patch that was refused may hold it. *)
  | Patch_not_saved
      (** Why can name a path of the server (issue #50018), so the server logs
          it and the answer does not carry it. *)

val path_refusal_to_string : path_refusal -> string

(** A patch file the server set aside, by its id or file name, with the reason
    code of [Patchbay_toml.refused_reason_to_string]. *)
type refused_file =
  { patch : string
  ; reason : string
  }

(** What the approval rules of the patches hold for a person when a guest's
    words are in the conversation. *)
type guest_asks =
  | Asks of Outside_text_laws.effect_kind list  (** [[]] when no rule names guests. *)
  | Asks_unread
      (** The rules could not be read. Every call that leaves the conversation
          is held then ({!Outside_text_laws.decide}). *)

(** Who may mention the Keeper in a channel without an invitation. *)
type mention_list =
  { channel_ids : string list
  ; member_ids : string list  (** People and bot users. *)
  }

(** Whether a guest's request can reach the Keeper through the patches now. *)
type path_state =
  | Path_open of
      { patch_id : string  (** The patch that takes the request. *)
      ; mention_list : mention_list option
          (** The allowlisted Slack mentions it also takes. *)
      ; asks : guest_asks
      ; reviewed : bool  (** A walk reviews each answer to a guest before it goes. *)
      }
  | Path_not_wired  (** Issuing a code opens one. *)
  | Path_off of { patch_id : string }
  | Path_writer_filtered of { patch_id : string }
      (** The patch wires the Keeper but does not take invited guests. *)
  | Path_not_vouched of { patch_id : string }
      (** The patch's owner may not open this Keeper, or a gate holds it. *)
  | Path_unreadable of refused_file list
      (** One of these files may hold the path, so no guest passes and no code
          is issued. *)

type guest =
  { keeper_name : string
  ; grant_id : Authz_types.Slack_guest_grant_id.t
  ; sender_team_id : string
  ; user_id : string
  }

(** What Slack says about one account now. *)
type profile =
  { user_id : string
  ; team_id : string option  (** The account's own workspace. *)
  ; display_name : string option
  ; real_name : string option
  ; handle : string option
  ; bot : bool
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
  ; path_state : Authz_types.Engine_name.t -> path_state
  ; guest_name : guest -> string option
  ; channel_name : Authz_types.Engine_name.t -> channel_id:string -> string option
      (** The name on record of a channel of the Keeper's app. Never asks Slack. *)
  ; profiles : Authz_types.Engine_name.t -> user_ids:string list -> profile list
      (** Asks Slack with the Keeper's own app. An account Slack did not
          describe is left out. *)
  ; app_name : Authz_types.Engine_name.t -> string option
      (** The name Slack shows for the Keeper's app, which need not be the
          Keeper's. [None] when it was not read. *)
  }

(** ["/api/v1/auth/keepers/slack-guests"]. *)
val path : string

(** {!path} and ["/"]: a grant id follows it. *)
val entry_prefix : string

(** ["/api/v1/auth/keepers/slack-profiles"]. *)
val profiles_path : string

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
    revocations, and unused invitation references. [invitations] is [null] when
    the server could not read them. No Slack IDs or invitation data are
    disclosed to another manager. Another administrator of an Operator
    Keeper receives only the [editor_patch_id] of an open request path
    for navigation. No guest path details are sent with it.

    Each guest carries [let_in_at_ms], when a code let them in. The owner also
    reads [guest_path] ({!path_state}), where an open path names in
    [mention_list] the [channels] and [members] that need no invitation
    ([null] without such a list, and for a person's Keeper, which takes no
    mention from one), says what waits for a person in [asks] ([null] for
    {!Asks_unread}) and whether answers are [reviewed], and [former_guests]:
    the accounts let in before this registration, which nothing admits until
    they are invited again. An unregistered or suspended owner reads their number
    as [former_guest_count]. *)
val list
  :  t
  -> Authz_browser_request.request
  -> query:(string * string) list
  -> Login_routes.answer

(** GET of the Slack profiles of everyone {!list} names to the owner: the
    owner, the guests, the former guests and the members of the mention list.
    It is a request of its own because Slack answers it, and {!list} waits for
    nobody. A 200 [{"profiles": [{"slack_user_id": ..., ...}]}], where an
    account that Slack did not describe, or placed in another workspace than
    the one on record, is absent. Without the installation of the registration
    nobody is described. A 403 for anyone but the registered owner. *)
val profiles
  :  t
  -> Authz_browser_request.request
  -> query:(string * string) list
  -> Login_routes.answer

(** Ends the grant and every other live grant of the same Slack account for
    that Keeper, those of an earlier registration included. Whoever may change
    the Keeper may ask: any Admin for an Operator Keeper, whose registered owner
    may be away, and only the owner for a Person Keeper. An Admin reads the
    grant ids in {!Login_credential_routes.list}. Neither that list nor an
    answer here holds a Slack ID.

    [grant_id] is the rest of the path after {!entry_prefix}, and [query]
    holds [keeper] once and nothing else; the body is not read. The answer is
    a 204, a 400 for a grant id or a query that does not parse, a 404 for an
    id that names no live grant of that Keeper (a grant of another Keeper gets
    the same 404), or a JSON [{"error": ...}]. The named grant ends first. When
    it has ended and another could not, [code] is
    [slack_guest_older_grants_left]: read the list for the ones that stay. *)
val revoke
  :  t
  -> Authz_browser_request.request
  -> grant_id:string
  -> query:(string * string) list
  -> Login_routes.answer

(** [body] is [{"keeper": ...}], a string. Gives the person of the session a
    one-time guest code of that Keeper ({!Slack_guest_codes.issue}), to hand
    to a Slack person who then sends it to the Keeper's app by direct
    message: a 200 [{"code": ..., "invitation_id": ..., "issued_at_ms": ..., "expires_at_ms": ..., "app_name": ...}] that no cache keeps.
    [app_name] is {!type:t}[.app_name], or [null], for the text that tells the
    Slack person which app to look for.
    A 400 for a body that does not parse, and a 403 for a Keeper the person
    may not change, whether the Keeper is there or not. Only an authenticated
    owner with a matching installation may open the guest path. A refusal
    prevents issue. The registration must still match after the path opens.

    On HTTP 500, [code] names a confirmed refusal before issuance only for
    [guest_path_patch_not_saved] and [guest_invitation_reference_failed].
    [guest_invitation_not_saved] gives out no code either, and the list may
    show its reference. Without a receipt, read the list before making another
    invitation. *)
val code : t -> Authz_browser_request.request -> body:string -> Login_routes.answer
