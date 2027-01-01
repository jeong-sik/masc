(** Shared quota/rate/failure ordering over the actual candidate observation.
    {!order} preserves every candidate and declared order within each class.
    {!order_exact} sets aside the candidates a provider asked not to be called
    yet and still returns them. {!stated_until} is the time such a candidate
    was told; a Keeper walk reads it before each call. None of them confers
    dispatch or mutation authority. *)

type walk_start =
  | Fresh_walk_by of Runtime_candidate_backpressure.recorder
  | Every_mark_demotes

type policy =
  | Keeper_walk of
      { start : walk_start
      ; rest_sec : retry_after:float option -> float
      }
      (** A rate observation demotes until [noted_at +. rest_sec ~retry_after]
          and orders nothing after it (RFC-provider-path-rest §3.3,
          2026-11-06). Other Keepers' failures demote, while a fresh recorder
          retries its own marks. A deferred/one-shot walk demotes every
          failure. The caller supplies its existing rest policy; this query
          invents no TTL or recorder. *)

val rate_limit_rest_sec : retry_after:float option -> float
(** Shared rate policy for Keeper and Exact walks. The extracted decision
    respects shorter provider deadlines even if a retry uses a minimum. *)

val path_release :
  now:float -> scope:Runtime_quota_window.scope ->
  candidate:Runtime_candidate_backpressure.candidate ->
  (float * Runtime_standing_laws.until_by) option
(** End and owner of the last rest on one Keeper path. A scope reset wins
    a tie with the candidate rate wait, as in Quotas. Failed attempts and
    credential status alone never impose a timed rest. *)

val next_path_change :
  now:float -> scope:Runtime_quota_window.scope ->
  candidate:Runtime_candidate_backpressure.candidate -> float option
(** Earliest future expiry across the scope and model windows, provider wait and
    local throttle. This may precede {!path_release}. *)

val order :
  now:float -> policy:policy ->
  quota_scope_of:('a -> Runtime_quota_window.scope option) ->
  candidate_backpressure_of:('a -> Runtime_candidate_backpressure.candidate option) ->
  'a list -> 'a list
(** Resolve both projections once per occurrence, in declaration order.
    The extracted stable partition follows [Runtime_standing_laws.all_demotions].
    Missing projections contribute no evidence and never remove an unresolved
    declared identity.

    Because failed attempts carry no TTL (#38174), [Fresh_walk_by recorder]
    keeps marks recorded by [recorder] undemoted so the next cycle retries
    recovery, while peer Keepers and [Every_mark_demotes] walks demote the
    candidate behind its siblings. *)

type stated_path
(** A member of the original walk with its own independent lower bound
    and the handles needed to observe a later account or model report. *)

type release_source = Model_report | Provider_date

val checked_path :
  now:float -> runtime_id:string -> until:float -> source:release_source ->
  scope:Runtime_quota_window.scope option ->
  candidate:Runtime_candidate_backpressure.candidate option ->
  stated_path
(** Capture a wait learned in a preflight check. Only a dated model report
    can be superseded. Every independent provider date remains a floor. *)

val stated_wait :
  now:float -> runtime_id:string ->
  quota_scope_of:('a -> Runtime_quota_window.scope option) ->
  candidate_backpressure_of:('a -> Runtime_candidate_backpressure.candidate option) ->
  'a -> (float * stated_path) option
(** As {!stated_until} with the observations that determined the wait. *)

val path_ready : now:float -> stated_path -> bool
(** Have all independent and replaceable waits for this path ended? *)

val holds_runtime : now:float -> runtime_id:string -> stated_path -> bool
(** Whether this particular runtime is still held by the captured wait,
    including a provider date not present in the current standing. *)

val walk_release :
  now:float -> waiting_on:string -> release_at:float -> stated_path list -> string * float
(** Only paths of the original walk can release it early. Equal dates
    keep walk order. The original date bounds when to reconsider the
    walk, whose admission checks still run on every attempt. *)

val stated_until :
  now:float ->
  quota_scope_of:('a -> Runtime_quota_window.scope option) ->
  candidate_backpressure_of:('a -> Runtime_candidate_backpressure.candidate option) ->
  'a -> float option
(** The time the provider stated for the candidate, while that time is still
    ahead of [now]. The latest account or model reset and the candidate's
    own usable Retry-After all have to pass. [None] for a rest MASC chose (an undated
    quota observation, a rate limit without a usable Retry-After), for a
    failed-attempt mark, and for a candidate whose projections are missing.
    {!order_exact} holds a candidate back on this value, and a Keeper walk
    does not call one before it (RFC-provider-path-rest 6.1, K1). *)

val provider_hold_until_text : float -> string
(** Describe a provider's stated deadline in diagnostics. If it has no
    RFC 3339 representation, say so and retain the original Unix value.
    This is display text only. Use the original value for scheduling. *)

type 'a exact_order =
  { walk : 'a list
      (** The candidates that may be called now, declared order kept inside
          each group: those nothing rests first, then those resting on a rest
          MASC chose (an undated quota observation, or a rate limit inside the
          floor because it carried no usable Retry-After). *)
  ; held : ('a * float) list
      (** The candidates not to be called before the paired time, which the
          provider stated: the reset of the candidate's quota scope or the end
          of its own usable Retry-After, whichever is later. Declared order. *)
  }

val order_exact :
  now:float ->
  quota_scope_of:('a -> Runtime_quota_window.scope option) ->
  candidate_backpressure_of:('a -> Runtime_candidate_backpressure.candidate option) ->
  'a list -> 'a exact_order
(** What an Exact-output lane, an official-client one-shot or a media call
    walks at [now]. A held candidate is not removed: it is in [held], and a
    read at a [now] past its time finds it in [walk] again. A caller treats a
    held candidate as one that was called and refused for its account's rest,
    without the call. Nothing wakes a walk when a held time passes: each
    caller's own trigger walks again. A candidate whose projections are
    missing is never held. Failed-attempt marks are not read. [walk] is
    [ready @ resting] of {!split_exact} at the same [now]. *)

type 'a exact_split =
  { ready : 'a list
      (** The candidates that may be called now and nothing rests, declared
          order. *)
  ; resting : 'a list
      (** The candidates that may be called now but rest on a rest MASC
          chose (an undated quota observation, or a rate limit inside the
          floor because it carried no usable Retry-After), declared order.
          Their provider gave no time, so only a call tells whether the
          rest is over. *)
  ; held : ('a * float) list  (** As in {!exact_order}. *)
  }

val split_exact :
  now:float ->
  quota_scope_of:('a -> Runtime_quota_window.scope option) ->
  candidate_backpressure_of:('a -> Runtime_candidate_backpressure.candidate option) ->
  'a list -> 'a exact_split
(** {!order_exact} with the candidates nothing rests kept apart from the
    resting ones. A walk that chooses among free seats reads this, so that
    a resting candidate's free seat does not win over a busy candidate
    nothing rests. *)

type observation =
  | Answered of { started_at : float option }
  | Rate_limited of { retry_after : float option }
  | Hard_quota of
      { source : Runtime_quota_window.refusal
            (** the typed constructor that refused: a 402 or the provider's
                hard quota *)
      ; resets_at : float option
      }
  | Credential_refused of { noted_at : float }
      (** The provider refused the credential itself. Shown to operators
          ({!Runtime_credential_refusal}); it orders nothing. *)

val observe :
  candidate:Runtime_candidate_backpressure.candidate option ->
  quota_scope:Runtime_quota_window.scope option -> observation -> unit
(** Record only facts about the actual dispatched frozen candidate/scope.
    [Answered] precedes syntax/domain validation. It clears candidate evidence
    older than the observed attempt start, undated quota, and a
    provider-stated reset window recorded before that start. A missing or
    non-finite start keeps candidate evidence and stated windows. Either way
    the answer becomes the candidate's last answer.
    A rate limit never exhausts sibling credentials. [Answered] also clears a credential
    refusal noted on the scope. No ownerless failed-attempt is created.
    [None] means the attempt did not retain that identity, not a live lookup. *)

val observe_at :
  now:float -> candidate:Runtime_candidate_backpressure.candidate option ->
  quota_scope:Runtime_quota_window.scope option -> observation -> unit
(** As {!observe}, using the finite Unix time the result was received.
    Reporting, usage reads and other callbacks can finish much later. *)

val observe_http_error :
  now:float -> candidate:Runtime_candidate_backpressure.candidate ->
  quota_scope:Runtime_quota_window.scope ->
  Llm_provider.Http_error.http_error -> unit
(** HTTP 402 / typed Hard_quota, and HTTP 400/403/422/429 structured
    account-quota envelopes, record account-scoped [Hard_quota] facts; other
    429 responses record candidate-only rate facts using the existing
    body/header parser. Other refusals, local admission, capacity and network
    failures create no ownerless Fleet mark. *)
