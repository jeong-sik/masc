(** The exchanges waiting for their operator to come back from the browser.

    Between {!Keeper_oauth_flow.begin_authorization} and the callback there is
    a verifier that has to survive, and nothing else does: the provider
    returns a code, and only the verifier proves that code belongs to the
    request that asked for it.

    In memory, on purpose. A verifier is the one secret in this flow that is
    supposed to be short-lived, and writing it to disk would keep it past the
    minute it is useful for. A server restart during a login loses that
    login, which is the correct outcome -- the operator starts again, and a
    code arriving with no verifier to match it could not have been proven to
    belong to anyone.

    There is no sweeper. Expiry is checked when a state is looked up, so a
    login nobody finishes keeps only non-secret terminal metadata after the next lookup
    expires it, and no fiber exists to wake up and find nothing. *)

type in_flight = {
  pending : Keeper_oauth_flow.pending;
  discovered : Keeper_oauth_discovery.t;
      (** What the server answered when this exchange started. Kept rather
          than asked again: the callback has to redeem at the same token
          endpoint the authorize call was built from, and a server that
          moved between the two would otherwise be redeemed at the new one
          with a code minted by the old. *)
  client : Keeper_oauth_client_store.login_client;
      (** Held with the exchange rather than looked up again at the
          callback: the redemption has to name the client the code was
          issued to, and a registered client exists nowhere else until the
          callback records it. *)
  token_auth_method : Keeper_oauth_provider.token_endpoint_auth_method;
      (** Declared token endpoint authentication preference captured at start. *)
  allow_missing_callback_iss : bool;
      (** Declared RFC 9207 callback compatibility flag captured at start. *)
  others : string list;
      (** The other Keepers that are to use the login once it is finished. *)
}

type t
(** One table serializes Eio fibers and non-Eio callers, including system
    threads and Domains. Publication and deletion callbacks participate in
    that same exclusion; an Eio waiter yields while the table is busy. *)

val create : base_path:string -> unit -> t
(** A fresh owner for an explicitly resolved workspace namespace. Production
    callers share {!for_base_path}; isolated callers can own a fresh table. *)

val for_base_path : string -> t
(** The existing process-local workspace registry, shared by server callbacks
    and identity-tool publishers. No filesystem or network operation occurs. *)

type scope = private {
  base_path : string;
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
}

(** Where the Keeper's account gets its token: from its own secrets, or from a
    login that several Keepers share ({!Keeper_shared_login}). The record on
    disk decides. One that cannot be looked for is not "its own": the Keeper's
    old account would come back. *)
type place = Its_own | Shared_login | Unreadable_place of string

type attachment
(** One Keeper's connection as it was when it was captured, and the credential
    it had then. The credential of a shared login is the same one for every
    Keeper that uses it, so one Keeper's renewal reaches the others' calls. *)

type catalog_publication
type catalog_observation
type 'a publication = Published of 'a | Publication_superseded | Publication_failed of string

val capture_attachment :
  t -> keeper:string -> provider_id:string -> account:Keeper_oauth_account.t -> attachment
(** Capture before reading credentials or beginning asynchronous work. This is
    a publication precondition, not permission to invoke a remote tool. *)
val attachment_scope : attachment -> scope
val attachment_place : attachment -> place
val forget_selection : attachment -> unit
(** A missing or changed external login retires only the observed selection. *)

val select_attachment : attachment -> fingerprint:string -> string option
(** Select the currently observed host login on an authorized account read.
    [fingerprint] is an internal digest. Only a random, process-local id
    is returned to the viewer. Neither grants permission to use the login.
    [None] on a conflicting newer selection. *)
val matches_selection : attachment -> fingerprint:string -> revision:string -> bool
(** Does not mint a selection. A changed fingerprint retires the observed
    selection. Also require [attachment_current]
    to reject a stale capture. *)

val catalog_scope : catalog_publication -> scope
val attachment_current : attachment -> bool
val renewed_since : attachment -> attachment option
(** The attachment as it is now, when the login this one was captured from has
    been renewed since. [None] while the captured one is still current, once
    the connection was detached, after a new login (it may be another user of
    the service), and when the renewal could not be stored. *)

val login_goes_on : attachment -> bool
(** Whether what was opened with this attachment may go on: it is current, or
    its login was only renewed since. {!attachment_current} is stricter. *)

val observe_catalog : attachment -> catalog_observation
(** Capture the catalog revision before reading a list without superseding a refresh. *)
val begin_catalog_if_unchanged : catalog_observation -> catalog_publication option
(** Claim the observed list only if no refresh has started in this scope since
    the observation. The check and claim run under the same lock. *)
val begin_catalog : attachment -> catalog_publication option
(** [None] means the captured attachment is no longer current. A newer catalog
    request supersedes earlier catalog publishers in the same scope. *)
val publish_catalog :
  catalog_publication -> write:(unit -> (unit, string) result) -> unit publication

(** {1 Renewing a credential}

    Many services replace the refresh token on every renewal, so it is sent
    once and what comes back is stored whatever happened to the Keeper that
    sent it. *)

type renewal_end =
  | Renewal_stored
  | Renewal_failed of { may_pass : bool; reason : string }
      (** [may_pass]: the same request may work later. *)
  | Renewal_abandoned  (** The caller was cancelled before the service was asked. *)

type renewal

type renewal_turn =
  | Ask_the_service of renewal
      (** The caller renews, and says so with {!end_renewal} however it ends. *)
  | Another_is_asking of renewal_end Eio.Promise.t
  | Already_renewed of attachment
      (** Renewed since [attachment] was captured. This one has the new token. *)
  | Not_this_login
      (** Disconnected, or logged in again: maybe as another user. *)

val begin_renewal : attachment -> renewal_turn
val end_renewal : renewal -> renewal_end -> unit
(** Wakes the waiters. Also from a cancelled fiber. *)

val publish_renewal :
  attachment -> write:(unit -> (unit, string) result) -> attachment publication
(** Store what the service answered. Refused only when the credential it
    renews is not there any more; a Keeper taken off meanwhile does not stop it.
    Invalidates borrowed observations before attempting writes, and returns the
    resulting revision on success. A failed write can have changed storage; no
    rollback is implied. *)
val note_login_ended : attachment -> at:float -> unit
(** A renewal through [attachment] learned that only a new login brings its
    credential back, for every Keeper that uses it. Dropped when the credential
    was replaced meanwhile. The next login, renewal or disconnect forgets it,
    and so does a restart. *)

val login_ended_at :
  t -> keeper:string -> provider_id:string -> account:Keeper_oauth_account.t -> float option
(** When {!note_login_ended} first said so of the credential held now. *)

val shared_login_ended_at :
  t -> provider_id:string -> account:Keeper_oauth_account.t -> float option
(** {!login_ended_at} of the login that Keepers share under this name. *)

val install_change_observer : (base_path:string -> keeper:string -> unit) -> unit
(** Called with the table's [base_path] and the Keeper whose attempts a status
    reader would now see differently: {!remember} held a new attempt,
    {!take} admitted a callback, {!finish} recorded an outcome,
    {!note_login_ended} marked a credential,
    {!publish_login} was interrupted, or {!change}/{!retire_keeper} ran.
    A credential that several Keepers share is reported for each of them that
    this table has met. It gets no provider, state, verifier, code or URL. Expiry is a deadline, not a
    change, and is not reported; a read, a refused start, a repeated
    callback and a finish nobody admitted change nothing and are not
    reported either.

    It runs under the table's lock, so it must not call back into this
    table, must not yield and must not raise. The last installed observer
    wins. *)

(** {1 Changing where Keepers get their tokens} *)

type 'a shared_login =
  | Left_alone
      (** This change does not write it. A renewal of it that is on its way is
          still stored, whatever happens to the change. *)
  | Replaced_if of ('a -> bool)
      (** Whether the shared login is another one now, or gone. Calls that hold
          the old one do not take the new one up: it may be another user. A
          [write] that raises is taken to have replaced it. *)

type 'a change = {
  taken_off : string list;
      (** Keepers that lose the login they have here. Their pending starts, open
          consents, calls and publications for this account are invalidated, and
          their own credential with them, even if [write] fails. *)
  joining : string list;
      (** Keepers that are to use the shared login. The same is invalidated for
          each of them whose record [write] wrote. One that it did not reach
          goes on with what it has, also when a renewal of that is on its way:
          to drop the answer would end a login that nobody replaced. *)
  write : unit -> 'a;
  shared_login : 'a shared_login;
}

val change :
  t -> provider_id:string -> account:Keeper_oauth_account.t ->
  decide:
    (renewing:(string -> renewal_end Eio.Promise.t option) -> ('a change, 'e) result) ->
  ('a, 'e) result
(** Decide and write under one lock, so nothing decided on has changed by the
    time it is written. An [Error] of [decide] leaves everything as it was.
    [renewing keeper] is the renewal of that Keeper's own credential that is not
    answered yet; wait for it outside this function.

    [decide] and [write], like every publication and deletion callback, must be
    short local I/O and must not call back into this table or the network. This
    registry does not coordinate separate processes or undo remote effects. *)

val retire_scope :
  t -> keeper:string -> provider_id:string -> account:Keeper_oauth_account.t ->
  local_delete:(unit -> ('a, string) result) -> ('a, string) result
(** {!change} for one Keeper and nothing to decide. New explicit work after this
    boundary can capture the new scope. *)

val retire_keeper :
  t -> keeper:string ->
  local_delete:(unit -> ('a, string) result) -> ('a, string) result
(** Retire every provider scope and in-flight/admitted login owned by [keeper]
    before running [local_delete], serialized under this workspace's
    publication lock. Borrowed attachments, pending starts, and admitted
    callbacks for [keeper] are invalidated even if [local_delete] fails; scopes
    and entries belonging to other Keepers are untouched. Fires the change
    observer once when any scope or entry for [keeper] was retired. *)

type admission
(** Where one start request stands among the starts this table has admitted.
    Taken when the request arrives, before discovery or registration, so two
    starts for one Keeper and provider keep the order they were asked in even
    when the earlier one's network calls finish last. The order is per
    Keeper, provider and account: a start for another scope neither outranks nor is
    outranked by this one. *)

val admit :
  t -> keeper:string -> provider_id:string -> account:Keeper_oauth_account.t -> admission

type stale_start =
  | Newer_start_admitted
      (** A start for the same Keeper and provider was admitted after this
          one and is already held. Its operator was shown that start's
          consent URL, so this earlier one must not replace it. *)

val remember :
  t -> admission -> now:float -> ttl_sec:float -> in_flight -> (string, stale_start) result
(** Hold an exchange until [now + ttl_sec]. Keyed by the pending's own state,
    which is what the callback will carry back. Returns an independent non-secret
    attempt id for authenticated completion observation.

    The held exchange supersedes any earlier consent still waiting for the
    same Keeper and provider. It is refused instead when a later-admitted
    start for that scope is already held. *)

val take : t -> now:float -> state:string -> in_flight option
(** Look up an exchange by the state a callback echoed, and atomically admit its callback, removing the verifier.

    Removed, not read: a state is redeemed once. A second callback carrying
    the same state finds nothing, which is what a replayed callback should
    find. An entry past its expiry is also nothing, and becomes [Expired] on the way
    past. *)

val awaiting :
  t -> now:float -> attempt_id:string -> keeper:string -> provider_id:string ->
  account:Keeper_oauth_account.t -> in_flight option
(** The exchange of an attempt still waiting for consent, read and left in
    place. A provider that refuses the client at its own authorize page never
    sends the browser back (RFC 6749 4.1.2.1), so the operator is the only
    one who sees it; this is what their report is checked against. [None] is
    an attempt that is unknown here, admitted, finished or past its window. *)

val waiting : t -> now:float -> int
(** How many exchanges are still inside their window. For an operator screen
    that wants to say a login is in progress; expired entries do not count
    even if they have not been walked past yet. *)

(** A non-secret handle, generated independently from callback state. *)
type completion = Tools_discovered of int | Credentials_published_discovery_failed

type shared_with = {
  users : string list;  (** The other Keepers that use the login now. *)
  not_added : string list;  (** Chosen, and not using it after all. *)
  stopped : string option;  (** Why the change stopped before they were added. *)
  without_tools : (string * string) list;
      (** They use the login, but its tool list was not written down for them,
          and why. *)
}
(** What a login that several Keepers use came to for the other ones. *)

type credential_write = Refresh_token | Client | Access_token | Expiry
type credential_publication = private {
  completed_writes : credential_write list;
  interrupted_write : credential_write;
}
(** Earlier writes returned successfully. The interrupted write may also have
    changed storage before returning an error or raising; no rollback is implied. *)
type status = Awaiting_consent of float | Callback_admitted
  | Completed of { completion : completion; shared : shared_with option }
  | Failed of { shared : shared_with option }
      (** With [shared], the login is stored and used by those Keepers; only the
          Keeper that asked for it was not added. *)
  | Credential_publication_incomplete of credential_publication
  | Expired | Superseded
val status :
  t -> now:float -> attempt_id:string -> keeper:string -> provider_id:string ->
  account:Keeper_oauth_account.t -> status option
(** [None] means unavailable in this process/scope, never inferred expiry.
    Terminal metadata, including incomplete publication progress, is retired
    when the next attempt for the same scope is remembered. It is not a
    persistent credential journal and does not survive a server restart. *)

type 'a storing =
  | Its_own_login of (credential_write -> (unit, string) result)
      (** Runs the refresh-token, client, access-token and expiry writes in
          order. An error records [Credential_publication_incomplete] before it
          is returned. An exception records the same progress and is re-raised
          unchanged, including cancellation. *)
  | A_shared_login of ('a, string) result change
      (** As {!change}, except that the login being finished here stays admitted
          when its Keeper is one of the [joining]. The [write] returns an
          [Error] only when the login itself was not written. *)

val publish_login :
  t -> state:string -> decide:(unit -> ('a storing, string) result) ->
  (attachment * 'a option) publication
(** Store the tokens of an admitted callback. Where they go is decided here and
    not when the login began: another login may have taken the name meanwhile.
    An [Error] of [decide] writes nothing and is a [Publication_failed].

    The table remains locked through the decision, the writes and the failure
    recording; a newer start cannot interleave its publication.
    [Publication_superseded] means superseded or never admitted, and neither
    [decide] nor a write runs. Both must be short, must not call this table and
    must not perform network discovery. The ['a] is what the [write] of a shared
    login returned. *)

type settlement = Recorded | Not_admitted
val finish :
  ?shared:shared_with -> t -> state:string -> (completion, unit) result -> settlement
(** Only admitted callbacks can become terminal. Replay cannot replace a result.
    [Not_admitted] also prevents a late successful callback from claiming a
    completed attachment after disconnect retired its scope. *)
