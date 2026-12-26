(** Process-local provider quota windows for runtime lane failover.

    A hard-quota rejection that carries a provider [retry_after] is a fact
    with a stated end time: the account's quota window is exhausted until
    [resets_at].  Without remembering it, lane failover re-dispatches into
    the same provider on every turn until the window resets (measured
    2026-08-11: 103 keeper cycle failures in one day from exactly this).

    The table lives in process memory, so a restart forgets it and the next
    refusal teaches it again. An observation without a reset stops resting
    the scope at the cap after it was noted or at the next success. What it
    said of the account is a second fact that outlives that rest, and only a
    view reads it: {!type-reading} says when it ends.

    This module remembers that fact and lets candidate ordering act on it.
    An observation without a reset is an ordering preference for a Keeper
    walk, not an admission gate — a candidate demoted by it is still
    attempted when it is all the lane has left. A reset the provider stated
    is a time the walk does not call the candidate before: while another
    candidate can be called the walk skips it (K1), a walk left with only
    such candidates after a failure ends on the candidate that just failed
    (K5), and a walk whose every candidate waits from its start ends without
    calling any provider (RFC-provider-path-rest 6.1, K3). An Exact-output
    lane does not call a candidate before a reset the provider stated; it
    returns that candidate as held instead of dropping it. Sibling of
    {!Runtime_candidate_backpressure}; the table is shared across keepers on
    purpose because provider quota windows are account-scoped.

    A window with a stated reset expires at that time. Every read is given
    the time it asks about and changes nothing, so a view may ask about a
    later one.  A provider that stated no reset gets no
    invented one: {!note_observed_exhausted} records the observation, and it
    rests the scope for the hard-quota fallback the operator declared
    ([Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec], the same
    bound the failed cycle already waits) from the moment it was noted. After
    that the observation no longer orders anything; the next success on the
    scope clears it sooner (RFC-provider-path-rest §3.3, 2026-11-06).
    Coarse HTTP 429 / Provider.RateLimit does not establish credential
    ownership; it belongs to {!Runtime_candidate_backpressure}'s candidate-only
    observation instead. *)

type scope
(** A non-secret quota ownership key.  The representation is deliberately
    abstract so provider row ids, environment references, and file references
    cannot be mixed accidentally at call sites. *)

type refusal = Keeper_runtime_failure_route.hard_quota_source =
  | Payment_refused
      (** the account has to be paid for: an HTTP 402, or an official client
          that says so *)
  | Provider_quota_refused  (** the provider's typed hard quota, e.g. a spent usage window *)
(** The typed constructor a hard-quota refusal arrived as. *)

(** Who set the entry that rests a scope. *)
type cause =
  | Refused of refusal  (** a refused call *)
  | Usage_read  (** a usage read that found the gating window spent *)

(** {2 One standing for several processes}

    Every write below is one {!noted} value. A Keeper process tells the server
    each of its own. The server applies them in the order they reach it, and
    where that changes what it holds of a scope, every process takes the
    server's state of the scope in full ({!held_of}, {!adopt}). *)

type observed =
  { cause : cause
  ; noted_at : float
  ; rests_until : float
  }

type noted =
  | Spent_until of
      { resets_at : float
      ; cause : cause
      }
  | Spent of observed
  | Room_left of float
  | Succeeded of float
  | Payment_answered of observed
  | Small_request_answered of float

val apply : scope:scope -> noted -> bool
(** Take a note another process made, and say whether it changed what rests or
    refuses the scope. A later answer of a scope that nothing rests changes
    nothing. The observer is not told. *)

type window =
  | Until of
      { resets_at : float
      ; cause : cause
      }
  | Observed of observed

(** All that a process holds of one scope. *)
type held =
  { entry : window option  (** What decides the rest. *)
  ; paid : observed option  (** A rest that an answered payment ended. *)
  ; refused_call : observed option  (** The last one that no answer has settled. *)
  ; spent_read : observed option  (** The same of a usage read. *)
  ; answered_at : float option
  ; settled_at : float option  (** Through when refusals and reads are settled. *)
  ; room_at : float option
  }

val nothing_held : held
val held_of : scope:scope -> held

val adopt : scope:scope -> held -> unit
(** Hold exactly this of the scope, in place of what is held here. *)

val join : scope:scope -> held -> bool
(** Add to what is held here what another process holds, each fact by its time,
    and say what {!apply} says. *)

val observe_notes : (scope -> noted -> changed:bool -> unit) -> unit
(** Called after each note this process makes itself, on whichever thread made
    it, with what {!apply} says of it. *)

val standing_scopes : unit -> scope list
(** The scopes with an entry, whether or not it has passed. *)

(** {2 Notes} *)

val note_exhausted : scope:scope -> source:refusal -> resets_at:float -> unit
(** Remember that a refusal of kind [source] stated [scope] is exhausted until
    [resets_at] (Unix epoch seconds).  A later [resets_at] for the same
    scope extends the window and takes its cause; an earlier one is ignored
    so a stale retry hint cannot shorten a window a fresher response already
    established. *)

val note_read_spent_until : scope:scope -> resets_at:float -> unit
(** {!note_exhausted} for a usage read that found [scope]'s gating window
    spent until [resets_at]. *)

val note_observed_exhausted : scope:scope -> source:refusal -> unit
(** Remember that [scope] answered a hard quota rejection of kind [source]
    without stating when it resets.  No reset is claimed: the observation rests the scope from the
    wall-clock moment of this call for the hard-quota fallback cap, or until
    {!note_succeeded} clears it.  A scope that already has a stated window
    still ahead keeps it — the provider's own answer says more than an
    observation; a stated window that has already passed names no rest and
    gives way.  A scope a usage read found spent without a reset
    ({!note_read_without_reset}) keeps that answer while its rest lasts; a
    later refusal after it notes a new observation. *)

val note_read_without_reset : scope:scope -> unit
(** Remember that a usage read found [scope]'s gating window spent and stated
    no reset.  It rests the scope as {!note_observed_exhausted} does, and it
    answers the question that refusal leaves: {!answered_rest} reports it, so
    another read is not asked for the same scope while that rest lasts. *)

val note_read_without_reset_at : now:float -> scope:scope -> unit
(** Record the instant the provider answered. A report observer may
    publish a later answer before this rest reaches the store. *)

val note_read_room_left_at : now:float -> scope:scope -> unit
(** A usage read found room at [now]. If an earlier read found the window
    spent, that read no longer holds. It also explained every call refused
    before its rest ended, even one refused before the read itself, so all of
    them leave [unanswered] in {!read}. A call refused after that rest stays,
    because this read may be the one it prompted. When no spent read is held,
    every refusal stays: an account out of credits can have room in every
    usage window. The rest keeps its end, so no walk order changes. *)

val note_observed_exhausted_at : now:float -> scope:scope -> source:refusal -> unit
(** {!note_observed_exhausted} with the moment of observation given as [now]
    instead of read from the wall clock.

    The wall clock is the default moment, not the only one: it dates the
    rest and tells whether a held entry has passed, so a caller that already
    holds the moment (a test, a replay of a captured answer) should not be
    forced to re-read it. A delayed refusal cannot replace a newer observation.
    While the scope is live, reading at expiry preserves the cutoff for
    delayed publishers. A refusal from before a declared reset or the end
    of a usage read's rest cannot restart it. A refusal observed exactly
    at the cutoff may start a fresh rest. *)

val note_succeeded : scope:scope -> unit
(** A call on [scope] got through, so an observation recorded by
    {!note_observed_exhausted} no longer holds and is dropped.  A stated
    window is left alone: one call succeeding inside it does not make the
    provider's answer about a time untrue. The success can belong to a call
    sent before the time was stated: Claude Code and Codex report their
    windows during a turn. *)

val note_succeeded_at : answered_at:float -> scope:scope -> unit
(** As {!note_succeeded}, preserving any observation newer than the answer.
    A finite answer fences delayed undated refusals through its time across
    all live rows sharing the same scope. A stated reset still applies. *)

type payment_observation

val observed_payment : scope:scope -> now:float -> payment_observation option
(** The live observation of an HTTP 402 without a reset. A usage read,
    provider quota or stated reset never qualifies. *)

val payment_answered : payment_observation -> unit
(** Retire only this observation when a small request answers. A newer
    observation on the same account belongs to its own request. An older
    refusal cannot reinstate this observation. A new refusal at the same
    instant is independent and can start a rest. *)

val note_small_request_answered : sent_at:float -> scope:scope -> unit
(** The account answered the smallest request MASC sends, sent at [sent_at],
    so nothing it left [unanswered] by then holds. A call refused while that
    request was on the wire stays. It ends no rest; {!payment_answered} ends
    the one the request was sent for. *)

val is_exhausted : scope:scope -> now:float -> bool
(** Whether [scope] rests at [now] — a stated window or an observation whose
    rest has not passed.  {!active_until} answers the narrower question of
    when a stated window ends, and is [None] for an observation because the
    provider named no time. *)

type rest =
  | Reset_stated of float
      (** A reset the provider stated, in a refusal or a usage read. *)
  | Observed_until of float
      (** An observation without a reset, resting until its noted moment plus
          the hard-quota fallback cap. *)

val rest : scope:scope -> now:float -> rest option
(** When [scope]'s rest ends, and who set that time; [None] when nothing
    rests it at [now].  It reads the same entry {!is_exhausted} reads, so the
    two agree at every [now]. *)

type spent =
  { cause : cause
  ; rest : rest
  }

val spent : scope:scope -> now:float -> spent option
(** {!rest} together with who set it, for a surface that shows why [scope]
    rests. It reads the same entry, so [spent] is [Some] exactly when {!rest}
    is. *)

type reading =
  { spent : spent option
  ; unanswered : (cause * float) list
        (** What the latest refused call and the latest usage read that found
            the window spent said, each without a reset and with the moment it
            was noted. The cap ends how long the scope is held back, not what
            the account said, so these outlive the rest. One ends when
            - the account answers a call, or the smallest request, after it
              ({!note_succeeded_at}, {!note_small_request_answered});
            - the provider states a reset later than it. The stated window
              then explains every undated refusal from before that reset, an
              HTTP 402 included;
            - a later usage read finds room, for what the spent read explains
              ({!note_read_room_left_at}).

            A refusal reported late, from before one of these, is not left. *)
  }

val read : scope:scope -> now:float -> reading
(** {!spent} and what the account has left unanswered, from one look at the
    store. It is for a view: whatever orders or admits a call reads {!rest} or
    {!spent}, which end at the cap. *)

val standing_cause : cause -> Runtime_standing_laws.scope_rest_cause
(** The cause a view shows for a rest, or for one that is [unanswered]. *)

val standing_rest : spent -> float Runtime_standing_laws.scope_rest
(** A single translation from a quota observation to its cause, deadline
    and owner for candidate ordering and operator reads. *)

val standing_at : now:float -> scope:scope -> float Runtime_standing_laws.scope_rest option
(** Read {!standing_rest} directly for a walk that needs no [spent] value. *)

val cause_to_wire_name : cause -> string
(** The word a cause is written as in a JSON projection. *)

type answered_rest =
  | Stated_reset_ahead  (** a stated window that has not passed at [now] *)
  | Read_found_no_reset  (** {!note_read_without_reset}, not yet cleared *)

val answered_rest : scope:scope -> now:float -> answered_rest option
(** What a provider answer already says about [scope]'s rest, for a caller
    deciding whether a usage read could add to it. [None] when nothing rests
    the scope or only a refusal without a reset does: that refusal is the
    question a read answers. *)

val active_until : scope:scope -> now:float -> float option
(** [Some resets_at] when [scope] has a recorded window that has not
    yet passed at [now]; [None] otherwise. *)

(** The scope's own label for trusted diagnostics. File and official-client
    scopes can contain absolute paths; public projections must use opaque
    labels instead. *)
val scope_to_string : scope -> string

val scope_id : scope -> string
(** Opaque public ID shared by Setup groups, Runtime and Usage history. It
    preserves the existing history digest. An operator scope names a
    credential reference, client home or fallback provider row, not an
    authenticated provider account; replacing credentials in place does not
    change this ID. A person's API key scope names the person's provider
    account. This is a correlation label, never an authentication or
    mutation token. *)

module Scope_table : Hashtbl.S with type key = scope
(** Request-local indexes with the same identity as the quota store. *)

val scope_equal : scope -> scope -> bool
(** Whether two scopes name the same quota owner. *)

val official_client_home : scope -> string option
(** The home path of an official-client quota scope, if [scope] names one. *)

val sign_in_in_mac_keychain : scope -> bool
(** Whether [scope] is an official client that keeps its sign-in in the Mac's
    keychain, which a process outside the open Mac login cannot read. Codex,
    Kimi Code and Grok Build keep theirs in a file, so their refusal is about
    the account. *)

(** Where a scope's credential lives, for the admin account read. It names a
    reference (a row id, an environment variable, a file, a client home),
    never the secret it holds. *)
type source =
  | Source_provider_row of string  (** the provider row id: inline or no credential *)
  | Source_env of string  (** the environment variable name *)
  | Source_file of string  (** the key file path *)
  | Source_official_client_home of { client : string; home : string }

(** Who a scope's quota belongs to. A person's API key lives in that person's
    account store, not at a place the runtime config names, so it is its own
    case. A file or a client home under the person account root also belongs
    to a person; only {!Runtime_account_access.is_person_home} can tell. *)
type owner =
  | Credential_at of source
  | Person_api_key_of of Authz_types.Provider_account_id.t

val owner : scope -> owner

val scope_of_owner : owner -> (scope, string) result
(** The inverse of {!owner}. [Error] for a client name this build lacks. *)

val scope_of_person_api_key : Authz_types.Provider_account_id.t -> scope
(** Quota charged to one person's API key on a template provider. Two people
    on the same template, or an operator row with the template's id, never
    share this scope. *)

val scope_of_key_file : string -> scope
(** Quota charged to the key at this file location. *)

val scope_of_credential :
  provider_id:string -> Runtime_schema.credential option -> scope
(** Non-secret quota-scope identity for a provider row.  Provider hard quota
    is credential-account-owned, not provider-row-owned: two rows sharing one
    credential share one window (PR #28202 review).  [Env]/[File] carriers
    are keyed by their non-secret reference without encoding the carrier kind
    into a string prefix;
    [Inline] carries the secret itself, so it cannot serve as a shared name
    and falls back to the row's [provider_id], as does an absent
    credential. *)

val scope_of_claude_code_home : string option -> scope
val scope_of_codex_home : string option -> scope

val scope_of_acp_client : driver:Runtime_acp_driver.driver -> strip_env:string list -> scope
(** Deterministic non-secret quota scope for an ACP official client whose
    credentials live in the host OS keyring (e.g. Mistral Vibe [vibe-acp])
    rather than an explicit credential file or isolated account home. For
    Kimi Code and Mistral Vibe it names the folder a host started without the
    variables of [strip_env] signs in from ({!Runtime_acp_home.folder}); for
    Muse Code and Grok Build the folder of the operator's sign-in, which their
    hosts find from the server's own environment. *)
(** Official-client quota identity is the selected CLI home, not the provider
    row id. Two rows selecting the same home share observations; selecting a
    different home under the same row id does not reuse prior observations.
    Without an explicit home, the process's CLI home environment is sampled
    at materialization, or the client's default directory under HOME is used.
    A missing or non-absolute home is rejected before execution. *)

val scope_of_provider_row : provider_id:string -> scope
(** Fallback quota scope for an ACP provider row with no declared driver: the
    row id, never a driver name that happens to collide with one. *)

val reset_for_testing : unit -> unit
(** Drop every remembered window.  Test-only. *)
