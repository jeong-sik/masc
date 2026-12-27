(* [whoami] tells a browser who the server takes it for,
   the pages start a login, and the home page signs a browser out. *)

(** The pages and the who-am-I answer of the localhost preview of
    multi-account login (plan, preview scope P2).

    Each value is an answer of {!Login_routes}, so the server writes it as it
    writes a login answer. This module holds no HTTP type: the preview command
    (P3) reads the request and registers the routes.

    The pages hold no request data. The invitation token stays in the
    fragment of the link ({!Authz_activation.link}), which the browser does
    not send, and the script of the invitation page copies it into the form.
    A login started from either page comes back to
    {!Account_page.console_path}. *)

(** Validates an optional [?return_to=] query parameter from a sign-in link.
    Accepts strict host-relative paths validated by
    {!Oidc_login_transaction.Local_path.of_string} (starting with [/], never
    [//], no scheme or backslash). The unified dashboard target
    ["/dashboard#/account"] maps to {!Account_page.console_path}, which passes
    {!Oidc_login_transaction.Local_path} and 303-redirects back to
    ["/dashboard#/account"]. Absent or invalid inputs fall back to
    {!Account_page.console_path}. *)
val resolve_return_to : string option -> string

(** [GET /accounts/invite], the page that an invitation link opens: a form
    that starts a GitHub login with the token of the link. [nonce] is the
    nonce of its script. [github] is whether the server has a GitHub login
    client: without one the button cannot be pressed and the page says that
    the server has no GitHub login. When [google] is [true], the page also
    renders a [POST /auth/oidc/start] form. [return_to] overrides the default
    {!Account_page.console_path} when valid ({!resolve_return_to}). When
    [cookie_transport] is non-HTTPS, an explicit diagnostic callout warns about
    [__Host-] [Secure] cookie handling without weakening cookie security. An
    address with no token shows how to open the invitation again in place of
    the form. *)
val invite_page
  :  ?return_to:string
  -> ?cookie_transport:Authz_browser_request.cookie_transport_status
  -> google:bool
  -> nonce:Csp_nonce.t
  -> github:bool
  -> unit
  -> Login_routes.answer

(** [GET /]: for a browser with no session, a form that starts a GitHub
    login and no answer of a route. When the session routes do not say whether
    a session is open, the page says so in place of that form. A browser with
    a session goes on to the resolved [return_to] target (defaulting to
    {!Account_page.console_path}, which redirects to [/dashboard#/account]),
    where the person uses their subscriptions, Keepers and tokens, and signs
    out. When the server does not give the console (a 503 while the dashboard
    bundle cannot be read), the page stays, says so, and offers the sign-out
    ([POST /auth/logout]) in its place.

    [local_operator] is whether the request came from this computer and the
    local operator may sign in ({!Login_routes.local_operator_available}).
    The page then first says to run [masc dashboard], and where the key is
    for the dashboard's own form. A server with neither a GitHub nor a Google
    login then shows no login form and does not send the person to the
    operator (RFC sign-in-after-rbac 3.2). *)
val home_page
  :  ?return_to:string
  -> ?cookie_transport:Authz_browser_request.cookie_transport_status
  -> local_operator:bool
  -> google:bool
  -> nonce:Csp_nonce.t
  -> github:bool
  -> unit
  -> Login_routes.answer

(** [GET /auth/local] ({!Login_routes.local_link_page_path}), the page that
    [masc dashboard] opens with a one-time code in the fragment. Its script
    takes the code out of the address and sends it as [{"link": ...}] to
    [POST /api/v1/auth/local-login]. On a 200 it reads [/auth/session] and
    goes on to {!Dashboard_page.path} of [page] when the browser kept the
    cookie; a browser that dropped it (Safari over plain http) is told to open
    the link in another.
    Any other answer leaves the page saying what to do, which for a used or
    expired code is to run [masc dashboard] again. [cookie_transport] adds
    the note on [Secure] cookies over plain http, as on the other pages. *)
val local_link_page
  :  ?cookie_transport:Authz_browser_request.cookie_transport_status
  -> page:Dashboard_page.t
  -> nonce:Csp_nonce.t
  -> unit
  -> Login_routes.answer

(** The 400 of [GET /auth/local] when its [page] query names no
    {!Dashboard_page.t}: the page says to run [masc dashboard] again, sends
    no code, and takes the code out of the address. *)
val unknown_dashboard_page : nonce:Csp_nonce.t -> unit -> Login_routes.answer

(** [GET /api/v1/auth/whoami], judged as [Read_auth] by {!Auth_gate.decide}
    on a snapshot the zone could be trusted for ({!Authz_zone.read}), as
    every judgment of this interface is. A 200 JSON
    [{"principal": ..., "identity_provider": ..., "role": ..., "permission_set": ..., "binding": ...}],
    or a JSON [{"error": ...}] with a 401 or a 403
    ({!Auth_gate.is_unauthenticated}). [identity_provider] is the provider the
    person signs in with, ["google"], ["github"] or ["local_operator"]
    ({!Authz_external_identity.provider_label}). A service has none, so the
    member is not in its answer. [permission_set] is the set that narrows the
    role, an object of its [name] and [narrowed_permissions], the permissions of
    the role that it cuts, or [null] when none does: a set that an Admin holds
    narrows nothing. The scope of a personal access token cuts further, and the
    answer does not say it. *)
val whoami : Authz_zone.trusted -> now_ms:int -> Auth_gate.request -> Login_routes.answer

(** [/api/v1/setup/accounts/login], the subscription connect route of the
    server. The preview serves it, its status and its control under
    {!connect_prefix}, for a {!person} (plan D1-4). *)
val connect_path : string

val connect_prefix : string

(** [/api/v1/setup/accounts/verify]: one call of the person's own account
    (plan D1-6a). The console posts the account and the model to it. *)
val verify_path : string

(** A person that a [Manage_own_provider] route lets through, with the
    namespace their admission fixed. *)
type person =
  { user_id : Authz_types.User_id.t
  ; namespace : Authz_types.Account_home_namespace.t
  }

(** Resolve the namespace of a human already admitted by the route's gate.
    This lookup grants no access. *)
val with_namespace : Authz_zone.trusted -> Authz_types.User_id.t -> (person, Login_routes.answer) result

(** [Manage_own_provider], what {!person} judges a request for. *)
val person_access : Route_access.t

(** Judges the request for {!person_access} by {!Auth_gate.decide}. A
    request that does not pass gets the answer to write: a JSON
    [{"error": ...}] with a 401 or a 403. *)
val person
  :  Authz_zone.trusted
  -> now_ms:int
  -> Auth_gate.request
  -> (person, Login_routes.answer) result

(** Judges the request as [Manage_own_keeper] by {!Auth_gate.decide}: the
    person whose Keepers a Keeper route reads and writes (plan D1-5). A
    request that does not pass gets the answer to write, as for {!person}. *)
val keeper_owner
  :  Authz_zone.trusted
  -> now_ms:int
  -> Auth_gate.request
  -> (Authz_types.User_id.t, Login_routes.answer) result

(** Judges the request as GraphQL judges [Query.patchbay]: the caller must
    hold [CanReadState], which a PAT holds with [read_state] in its scope. A
    request that does not pass gets the answer to write, as for {!person}. *)
val patch_reader
  :  Authz_zone.trusted
  -> now_ms:int
  -> Auth_gate.request
  -> (Auth_gate.authenticated, Login_routes.answer) result

(** Judges the request as GraphQL judges [Mutation.savePatch] and
    [Mutation.deletePatch]: the caller must hold [CanBroadcast], which a PAT
    holds with [use_tool] in its scope. *)
val patch_writer
  :  Authz_zone.trusted
  -> now_ms:int
  -> Auth_gate.request
  -> (Auth_gate.authenticated, Login_routes.answer) result

(** Who asks for a turn of their Keeper. *)
type turn_caller =
  { person : person
        (** With the namespace their admission fixed: the turn starts the
            client of their account on a home under it (plan D2-8). *)
  ; pat : Authz_types.Pat_binding.t
        (** The personal access token that authenticated the request, or
            [Not_pat] for a session. The decision of the turn reads its
            scope ({!Authz_keeper_turn.decide}). *)
  }

(** Judges the request as [Manage_own_keeper], as {!keeper_owner} does, and
    gives the caller of the turn. *)
val keeper_turn_caller
  :  Authz_zone.trusted
  -> now_ms:int
  -> Auth_gate.request
  -> (turn_caller, Login_routes.answer) result

(** Who reads what they asked their Keeper and what it answered (plan
    S1b-3). The request is judged as [Manage_own_keeper], as {!keeper_owner}
    judges it, and as [Read_auth], as {!whoami} judges it: a personal access
    token needs both effects, so one that lists Keepers and lacks
    [read_state] reads no conversation. *)
val keeper_conversation_reader
  :  Authz_zone.trusted
  -> now_ms:int
  -> Auth_gate.request
  -> (person, Login_routes.answer) result

(** A 200 JSON [{"provider_accounts": [...], "runtimes": [...]}].

    - The accounts of the person that a list shows
      ({!Authz_provider_account.shown}: not those whose removal is pending
      or went through), as
      [{"provider_account_id":...,"kind":...,"integration_id":...}].
      ["kind"] is ["login"] or ["key"] (RFC
      a-persons-api-key-is-their-own-provider-account 3.8). The integration
      of both a login account and a key account is the one its record names.
      A key account has ["key"] too: ["readable"], or [key_missing] or
      [key_unreadable] as a use of the account answers
      ({!Runtime_key_account_files.key_state}), or [not_looked_at]. Nothing
      of the key is in the answer. An account whose removal did not go
      through has ["removal"]: [key_not_removed] or [home_not_removed], the
      stage that stayed, or [start_given_up]. Nothing spends such an
      account, and its owner asks for the removal again. An account whose
      key was to be replaced, where the start of the replacement wrote its
      intent and no record, has ["replacement"]: [start_given_up]. Nothing
      spends it either, and its owner asks for the replacement again or
      removes the account. An account with both has ["removal"] only.
    - The Runtimes they own ({!Authz_runtime.owned}) on the accounts shown
      that a turn would be let onto ({!Authz_provider_account.availability}),
      so none of an account with a removal or a replacement on it, as
      [{"runtime_id":...,"provider_account_id":...,"model":...}]: the model
      its record says it asks for, by the name the service calls it. [config]
      is the runtime.toml of the workspace, [None] when it could not be read.

    A model that is not read is [null], and ["unread"] says why:
    [configuration_unavailable],
    [template_not_declared] (runtime.toml no longer declares the account's
    integration) or [not_materialized] (the account can no longer be asked for
    what the record says, {!Runtime_person_template.question}). *)
val provider_accounts
  :  base_path:string
  -> config:Runtime_schema.config option
  -> Authz_state.t
  -> person
  -> Login_routes.answer
