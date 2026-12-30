(** Attaching one Keeper to one work service, from a keypress to credentials
    the Keeper's next turn can read.

    Two requests with a browser between them. The first says which Keeper and
    which provider and hands back a URL; the operator consents there; the
    provider sends the browser to the second, which redeems the code and
    writes what came back into that Keeper's secret projection.

    This is where the layering turns over. {!Keeper_oauth_session} knows an
    exchange and refuses to know that Keepers have secret directories; this
    module knows both, because it is the part of masc that owns the
    workspace. *)

val callback_path : unit -> string
(** The path every provider sends the browser back to. One path for all of
    them: which login a callback belongs to is the state it echoes, and a
    state is unguessable and redeemable once. *)

val client_metadata_path : unit -> string
val client_metadata_json : unit -> Yojson.Safe.t option
(** Public MASC Client ID Metadata Document, derived only from configuration.
    [None] means publication is disabled or there is no public HTTPS base URL. *)

val callback_json :
  ?request_authority:Server_request_authority.authority -> unit -> Yojson.Safe.t
(** The callback a login started now would name for a provider without a
    callback of its own: [{url}]. When [request_authority] is given, it follows
    the authority the request arrived on so local loopback requests stay local
    even when [transport.http_base_url] names a public host; otherwise it follows
    [transport.http_base_url], or the address the server bound when that is unset. A
    provider declared [callback = "loopback"] or [callback = "https"] carries
    its own in each row. *)

val declarations_json :
  ?request_authority:Server_request_authority.authority ->
  base_path:string ->
  unit ->
  Yojson.Safe.t
(** Every provider declared under [config/identity/], as a screen could list
    them. A provider with an explicit callback policy carries its resolved
    [callback: {kind: "loopback" | "https", url | problem}]. A
    readable declaration carries a tagged [app_state] object whose
    [kind] says whether the default account's operator app is on file:
    ["on_file"], ["none"], or ["problem"]. The last also carries the store's
    [problem]. For a saved app, [scope_state] says ["restricted"] or
    ["published"] without disclosing the scope list. ["unreadable"] means
    the file could not be read, so no field can be kept from it. A readable
    app that lacks a required secret still reports its scope policy.
    Each row also carries [apps: [{account, app_state}]], the default
    account first and then every account name with an app filed for this
    provider's group. Both views of the default app use the same read.
    [app_required] and [client_secret_required] name the prerequisites
    for a pre-registered client. Only an absent app falls back to the
    default account's, with discovery available for optional apps.
    When the apps directory
    cannot be listed, [apps] holds the default account alone and
    [apps_problem] says why. [mcp_url] is present for public endpoints that
    external clients can configure independently. A provider declaring [client_setup] carries it as
    [{url, steps, limits}], each step tagged by [look] the way
    {!Keeper_oauth_provider.setup_step} is, so a screen can show how to make
    the app before any Keeper is picked. A declaration nobody can read is
    itself [{id, problem}],
    because the alternative is a shorter list with no reason the provider is
    missing. No client id or secret is returned. *)

val set_client :
  base_path:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
      (** Which account name the app is filed under. A Google app made in
          personal mode signs in only the account that made it, so each
          Google account needs its own. *)
  client_id:string ->
  client_secret:string option ->
      (** [None] when the save leaves it out: the app with this client id
          keeps the secret it has on file, and a different client id gets
          none. Blank says the app has none. For a provider requiring
          a secret, a save that would leave the app without one is
          refused before changing the existing registration. *)
  scopes:string option ->
      (** Space-separated, and blank to ask for whatever the resource
          publishes. [None] when the save leaves them out: the app with this
          client id keeps the scopes it has on file, and a different client
          id asks for what the resource publishes. An app an operator
          brought is the authority on what it may be granted: asking for a
          scope it does not declare is refused, and adding that scope means
          reinstalling an app other people may depend on. *)
  (Yojson.Safe.t, string) result
(** Record an app an operator made themselves.

    Providers such as Google and Asana require an operator app. Each
    account name can have one app per client group for this install.
    {!start} uses the filed app unless the operator explicitly chooses a
    dynamic registration name for this login.

    Only an {!Keeper_oauth_provider.Oauth_exchange} login reads an app. For a
    provider that signs in another way the answer is an [Error] that names it,
    and nothing is written.

    The answer says whether a secret is on file and never what it is. It does
    say the scopes, which are not a credential and are the thing an operator
    most needs to check. *)

val start :
  ?github_account:Keeper_github_login_lane.account ->
      (** Require the declared GitHub CLI service and the observed account. *)
  ?request_authority:Server_request_authority.authority ->
  ?registration_client_name:string ->
      (** Explicitly request one of this provider's dynamic registration
          names for this login only. Without a choice a filed app takes
          precedence over the provider's default registration. *)
  ?transports:Keeper_identity_tools.transports ->
      (** How the provider is reached; production passes nothing and gets
          {!Keeper_identity_tools.http_transports}. *)
  ?registration_post:Keeper_oauth_post.t ->
      (** Transport for the RFC 7591 request. Defaults to a clock-bound
          HTTP POST. *)
  ?others:string list ->
      (** Keepers that are to use the login too. Asked of {!may_use} now, so
          that nobody signs in for nothing, and again when the login is stored. *)
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  keeper:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
      (** Which of the Keeper's accounts at this provider. Each account keeps its
          own tokens, client record and catalog; {!Keeper_oauth_account.default}
          is the one there was before a Keeper could hold several. *)
  now:(unit -> float) ->
  unit ->
  (Yojson.Safe.t, string) result
(** Begin a login. Finds the declaration, asks the provider's server where
    its authorization lives, uses the operator's app, the MASC metadata
    document or a fresh registration, and returns the URL to open along with a
    non-secret [attempt_id] for authenticated completion observation. Callback
    state is kept inside the browser URL only. The consent window is given as
    [expires_in], its length in seconds, so a reader on another clock waits
    it out without comparing clocks. The window starts when discovery and
    any registration are complete. [client] says which of the three the
    consent names, so a screen can offer {!record_client_document_refused}
    only for the document.

    Nothing is written here yet -- an operator who closes the browser leaves no
    trace on this side. A client registered for that login stays registered at
    the provider: this install keeps no registration management credentials
    (RFC 7592), so it cannot delete one. *)

val write_finished_credential :
  base_path:string ->
  provider:Keeper_oauth_provider.t ->
  finished:Keeper_oauth_session.finished ->
  Keeper_oauth_pending.credential_write ->
  (unit, string) result
(** One stage of storing a finished login in the Keeper's own secrets, as the
    callback runs it inside {!Keeper_oauth_pending.publish_login}. The refresh-token stage also
    removes the record of the client an earlier login used, so an interrupted
    publication never leaves a new token beside an old client. The client
    stage records the client that redeemed this login's code. *)

type shared_with = Keeper_oauth_pending.shared_with = {
  users : string list;
  not_added : string list;
  stopped : string option;
  without_tools : (string * string) list;
}

val without_tools_json : (string * string) list -> Yojson.Safe.t

type attached = {
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
      (** The account the login was started for. *)
  provider_label : string;
  expires_at : float option;
      (** When the provider said this credential lapses. Absent when it
          named no moment, which is a shape some providers issue rather than
          one this refuses -- see {!Keeper_oauth_session.expiry}. *)
  warning : string option;
      (** What the operator has to know before they walk away from the page,
          or [None] when the login left nothing hanging. Carried beside the
          success rather than raised as one: the credentials are on disk
          either way, and the thing worth saying is about what happens
          later. *)
  tool_discovery : (int, string) result;
      (** How many tools the provider named, or why asking did not work.

          Asked right here, because an operator who just consented wants to
          know whether it took, and a first tool call is a slow way to find
          out. A failure does not undo the attachment: the credentials are
          written either way, and {!refresh_tools} can be asked again. *)
  shared : shared_with option;
      (** [None] for a login that only this Keeper uses. *)
}

val refresh_tools :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  keeper:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  now:float ->
  (Yojson.Safe.t, string) result
(** Ask an attached provider what tools it has, and write the answer down.

    Done when a Keeper attaches, and whenever an operator asks. Not on a
    timer: a stale catalog is visible and fixable, while a timer is a
    network call nobody asked for. *)

val attached_tools_json :
  ?request_authority:Server_request_authority.authority ->
  base_path:string ->
  reads_keeper:(string -> bool) ->
  keeper:string ->
  unit ->
  Yojson.Safe.t
(** What every declared provider currently offers this Keeper, as a screen
    would list it: when it was found out, and the tool names. A provider this
    Keeper never attached to is listed as such rather than left out, because
    "not attached" and "attached with no tools" are different things to
    whoever is looking. Each declared row, the one whose default catalog does
    not read included, also carries [app_state], the default account's, and
    [apps] (with [apps_problem] when the apps directory cannot be listed), as
    {!declarations_json} gives them, so a screen can say which app each
    attached account logs in with, [shared_logins] (or
    [shared_logins_problem]), every login of the service that Keepers can
    share with the Keepers that use it, and [several_accounts], whether the
    service keeps logins under several account names apart
    ({!Keeper_oauth_provider.takes_several_accounts}).

    Two fields say how the service signs in, so a screen need not know any
    service by its id. [login_kept_here] is true where masc makes the login in
    the browser and keeps its tokens, and only there does {!set_client} take
    an app. [gh_hostname] is there only for a service that uses the Keeper's
    [gh] login, and is the host of that login.

    A provider declared [callback = "loopback"] or [callback = "https"]
    carries its own [callback: {kind: "loopback" | "https", url | problem}].

    A listing shares the default catalog between the service and its account
    row. The index of other Keepers' catalogs lasts for this request only.
    [reads_keeper] says whose private records the reader may read. The other
    Keepers named here, those attached to the same provider ([also_on]) and
    those that use a shared login, are only the ones it admits, so an empty
    list does not say that nobody else holds it. A shared login whose users
    cannot be read has a [problem] instead of [keepers]. The reason is only
    logged, because it names the Keeper whose record does not read. The caller
    has judged [keeper] itself. *)

val redirect_uri_for :
  ?request_authority:Server_request_authority.authority ->
  Keeper_oauth_provider.t ->
  (string, string) result
(** The redirect URI a login for this provider names:
    - for {!Keeper_oauth_provider.Server_callback}: the admitted
      [request_authority] when given, otherwise [transport.http_base_url] when set,
      falling back to the local loopback callback ([http://127.0.0.1:<bound port>/...]
      or [http://[::1]:<bound port>/...]) when [transport.http_base_url] is unset
      and [MASC_HOST] is unset or a wildcard bind;
    - for {!Keeper_oauth_provider.Loopback_callback}: always the RFC 8252
      loopback form ([http://127.0.0.1:<bound port>/...] when the server bound
      127.0.0.1 or a wildcard, [http://[::1]:<bound port>/...] when it bound
      ::1, and an [Error] for any other bind, 127.0.0.2 included);
    - for {!Keeper_oauth_provider.Https_callback}: an [https://] callback using
      an [Https] [Explicit_trusted_host] request authority when present, else
      [transport.http_base_url] when its parsed origin scheme is [Https], else an
      [Https] [Configured_bind] request authority, or an [Error] when none is
      available.
    - {!Keeper_oauth_provider.Https_or_loopback_callback} prefers this same
      HTTPS URL and falls back to a local HTTP origin on [localhost] or
      [127.0.0.1] only. *)

val finish :
  ?iss:string ->
  ?token_post:Keeper_oauth_post.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  state:string ->
  code:string ->
  now:float ->
  unit ->
  (attached, string) result
(** Redeem the code the browser carried and write the result into the
    Keeper's own secret scope: the access token and its expiry as env
    entries, the refresh token as a file entry, each at the name the
    declaration gives. When the provider rejects MASC's public CIMD document
    with [invalid_client], the rejection is recorded so the next login falls
    back to dynamic client registration automatically.

    Returns what an operator needs to read on the page they land on. Not the
    tokens: the browser that arrives here belongs to whoever followed the
    redirect, and the point of the exchange is that the credential goes to
    the Keeper rather than through a screen. *)

val attempt_status_json :
  base_path:string -> now:float -> keeper:string -> provider_id:string ->
  account:Keeper_oauth_account.t -> attempt_id:string -> Yojson.Safe.t
(** Authenticated exact-scope read of non-secret login completion facts. An
    attempt still awaiting consent carries [expires_in], the seconds left at
    [now]. Its expiry is not announced: a reader that waits
    for it reads again once [expires_in] has passed. One that ended carries
    [shared] when other Keepers use its login: [keepers] is everybody on it,
    and the rest is what the callback page says. A failed one with [shared]
    did store the login; only [keeper] was not added to it. *)

val reject_callback :
  ?provider_error:string ->
  ?iss:string ->
  base_path:string ->
  state:string ->
  now:float ->
  unit ->
  bool
(** Only a still-awaiting consent is rejected. Replay cannot fail an admitted
    callback. Returns [true] when [provider_error] was ["invalid_client"] for
    a CIMD login whose provider also offers dynamic client registration, [iss]
    passed RFC 9207 verification, and the per-provider CIMD rejection marker
    was persisted. *)

type client_document_refusal =
  | No_login_awaiting
      (** No attempt with this id is waiting for consent here: unknown,
          already admitted, finished or past its window. *)
  | Not_the_client_document
      (** The attempt names a registered or operator app, not masc's
          document. *)
  | No_registration_fallback
      (** The provider takes no dynamic registration, so recording the
          refusal would leave the next login with no client at all. *)
  | Record_failed of string

val client_document_refusal_message : client_document_refusal -> string

val record_client_document_refused :
  base_path:string -> now:float -> keeper:string -> provider_id:string ->
  account:Keeper_oauth_account.t -> attempt_id:string ->
  (unit, client_document_refusal) result
(** The operator saw the provider refuse masc's client document at its own
    authorize page, which never sends the browser back (RFC 6749 4.1.2.1).
    Recorded as the per-provider CIMD rejection a refused callback records,
    so the next login registers with the provider. The attempt has to still
    await consent, use masc's document and come from a provider that offers
    dynamic registration; it is left waiting, and the next start for the
    same Keeper and provider supersedes it. A CIMD login that later completes,
    or a disconnect, clears the record.

    The attempt is read under the pending table's lock and the record is
    written after it. A callback for the same attempt that completes in
    between clears the record first and this writes it again; the next login
    then registers, which still signs in. *)

type revocation =
  | Revoke_not_asked
      (** the operator did not ask, so nothing was sent *)
  | Revoke_not_published
      (** the provider publishes no revocation endpoint, or there was no token
          of ours to revoke (a GitHub CLI provider's credential belongs to
          [gh], which masc never wrote) *)
  | Revoke_not_sent of string
      (** no revocation request was sent because either metadata discovery
          failed before checking for an endpoint, or the client the token was
          issued to could not be named -- no record of the login's client, or
          one that cannot be read or used; the string says why *)
  | Revoke_revoked  (** the endpoint answered a success *)
  | Revoke_failed of string  (** the endpoint answered a refusal, or nothing *)

val disconnect :
  ?transports:Keeper_identity_tools.transports ->
      (** How the provider is reached. Production passes nothing and gets
          {!Keeper_identity_tools.http_transports}; a test injects its own so
          the best-effort revoke is exercised without the network. *)
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  keeper:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  revoke:bool ->
      (** Whether the operator also asked the provider to forget the token.
          Refused, with nothing deleted, for a login that other Keepers use. *)
  now:float ->
  unit ->
  (Yojson.Safe.t, Keeper_identity_tools.detachment_error) result
(** Detach one Keeper from one declared provider.

    Deletes the refresh token file entry, clears the access-token and expiry
    env entries, and deletes the tool catalog that made the attachment
    visible to the Keeper's runtime -- so the next turn stops offering its
    tools. A login that several Keepers share stays for the others: only this
    Keeper's use of it goes. With [revoke], then asks the provider, best effort, to forget the
    refresh token (RFC 7009) when it publishes a revocation endpoint, and
    reports that outcome separately: a local deletion and a provider
    revocation are not the same act, and a provider that cannot be reached
    does not undo the deletion. Without it no request is sent. Google ends
    every login of a project when one of its tokens is revoked, so masc does
    not decide this on its own. The [receipt_status] is [recorded] if the answer
    was saved under [.masc/identity/disconnects/<keeper>/<provider>.json] and
    [unconfirmed] if saving failed after deletion. [registration_reset] is
    [cleared] or [unconfirmed] for the provider's client metadata rejection
    marker, independently of whether a login was revoked. A [keeper] that is no
    Keeper's name ({!Keeper_id.Keeper_name.of_string}) is refused, and nothing
    is deleted. *)

val account_named : string option -> (Keeper_oauth_account.t, string) result
(** The account a request names: absent is {!Keeper_oauth_account.default},
    present and malformed is an [Error] that says why. *)

val may_use : config:Workspace.config -> Keeper_login_sharing.may_use
(** Whether an operator may put a login on the Keeper: it exists, and it is not
    somebody's own Keeper. *)

val revoke_login :
  ?transports:Keeper_identity_tools.transports ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  provider:Keeper_oauth_provider.t ->
  refresh_token:string option ->
  client:(Keeper_oauth_client_store.binding option, string) result ->
  client_issuer:string option ->
  now:float ->
  unit ->
  revocation
(** Ask the service to revoke a login whose files are already gone here. *)

val revocation_to_json : revocation -> Yojson.Safe.t

val write_disconnect_receipt :
  base_path:string ->
  keeper_name:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  Yojson.Safe.t ->
  (unit, string) result
(** What {!disconnect} leaves for an operator to read later. It replaces the
    last one of this Keeper, provider and account. *)

val forget_drive_quota :
  base_path:string -> provider:Keeper_oauth_provider.t -> account:Keeper_oauth_account.t ->
  string list -> unit
(** For these Keepers, when the provider is Google Drive. *)

val provider_of_id : string -> (Keeper_oauth_provider.t, string) result
(** Resolve a declared provider using the same registry as identity setup. *)

val login_options_in_body :
  Yojson.Safe.t -> (string option * Keeper_github_login_lane.account option, string) result
(** Decode the closed [oauth] choice. A GitHub account constraint and a
    dynamic client name are mutually exclusive. *)

val keepers_in_body : Yojson.Safe.t -> (string list, string) result
(** A JSON request body's ["keepers"]: the Keepers that are to use the login
    too. Absent is none; anything but a list of names is an [Error]. *)

val account_in_body : Yojson.Safe.t -> (Keeper_oauth_account.t, string) result
(** {!account_named} for a JSON request body's ["account"] member. A member
    that is not a string is an [Error]. *)

type google_drive_quota_fetch =
  access_token:string -> (int * string, string) result
(** Outbound [GET https://www.googleapis.com/drive/v3/about?fields=storageQuota,user]
    transport returning [(http_status, body)] or a transport error message. *)

val google_drive_quota_json :
  ?transports:Keeper_identity_tools.transports ->
  ?fetch:google_drive_quota_fetch ->
  ?refresh:bool ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  keeper:string ->
  account:Keeper_oauth_account.t ->
  now:float ->
  unit ->
  Yojson.Safe.t
(** Cloud storage quota and signed-in account metadata reported by Google Drive
    for a Keeper attached to [googledrive].

    Uses the Keeper's attached [googledrive] OAuth bearer token (renewing on
    demand and retrying once on 401), caches valid responses per
    [(base_path, keeper, account)] for a short window unless [refresh] is true,
    and invalidates that entry on disconnect or re-login. Never returns tokens. *)
