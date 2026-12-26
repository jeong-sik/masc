(** The last refusal of each credential scope that no answer has followed.

    A provider that answers "this credential is not valid" (HTTP 401, an
    official client reporting it is not logged in) states a fact about the
    credential, not about one turn. The Keeper walk rotates past it within the
    turn and keeps nothing ({!Keeper_turn_driver}: a credential denial is no
    ordering evidence), so the runtime list showed such a runtime exactly as
    it showed a healthy one (2026-11-12: one Keeper failed 49 turns on an
    invalid API key while its runtime row read as available).

    A refusal with no machine-readable reason (an HTTP 400 that names nothing
    the classifier knows) says nothing about the account by itself: a
    malformed request gets the same answer. Anthropic answers every request
    this way once a spend limit its user set is reached. The next Keeper
    attempt on such a scope sends the smallest request MASC composes first
    ([Keeper_scope_probe]); refused the same way, the scope refuses every
    request (RFC quotas-says-who-works-what-is-usable-and-when-limits-free
    §4 Q1).

    Who reads it:
    - the runtime standing ({!Runtime_standing}) blocks the account on
      [Credential_rejected] and on [Every_request_refused], and dates the
      block;
    - the media reader order puts a runtime whose scope {!refused_at} names
      after the others ([Runtime_agent]);
    - a Keeper attempt on a scope noted [Refused_without_reason] or
      [Every_request_refused] sends the smallest request before its own, and
      does not send its own while that one is refused. The Keeper lane order
      does not read it;
    - the operator alert reads {!held_for_person}, a second record kept
      beside the last refusal under the same lock.

    An entry stays until a call on the same scope gets an answer, or until an
    operator signs in there again and the client confirms the account: the
    refused credential is then replaced. The moment it was noted is returned
    with it, so a reader sees how old the observation is. The table lives in
    process memory. *)

type refusal =
  | Credential_rejected
      (** the provider refused the credential (HTTP 401, an official client
          that is not logged in) *)
  | Refused_without_reason
      (** a request on the scope was refused with no machine-readable
          reason. Not a fact about the account by itself. *)
  | Every_request_refused
      (** the smallest request was refused without a reason too *)

val note_refused : scope:Runtime_quota_window.scope -> at:float -> refusal -> unit
(** The provider refused [scope] at [at] (Unix seconds) for [refusal]. A
    later refusal replaces the earlier one, its kind included, except that
    [Refused_without_reason] leaves [Every_request_refused] in place: one
    refused turn says less than a refused smallest request. The check and the
    write are one step, so a note from another domain is not lost between. It
    reports to the rest observer
    ({!Runtime_candidate_backpressure.install_rest_observer}). *)

val note_answered : scope:Runtime_quota_window.scope -> unit
(** A call on [scope] got an answer, so the earlier refusal no longer
    describes it. It reports to the rest observer when it removed a
    refusal. *)

val note_answered_at : answered_at:float -> scope:Runtime_quota_window.scope -> unit
(** Clear only refusals observed by the time the call answered, or by the
    time the client was asked after an operator's login. Keep the latest
    finite answer for this live scope to ignore delayed refusals. *)

val refused : scope:Runtime_quota_window.scope -> (refusal * float) option
(** [scope]'s last refusal with no answer since, and when it was noted. *)

val probe_answered : scope:Runtime_quota_window.scope -> refusal * float -> unit
(** Clear only the observation returned by {!refused} before the probe.
    A sibling's later refusal survives even if its kind and timestamp match.
    A strictly older refusal cannot reinstate the settled observation. *)

val probe_refused : scope:Runtime_quota_window.scope -> at:float -> refusal * float -> unit
(** Promote that same observation to [Every_request_refused] only if it
    still holds when the probe finishes. *)

(** A refusal only a person can clear. *)
type for_person =
  | Rejected_credential  (** a [Credential_rejected] was kept *)
  | Refused_smallest_request
      (** an [Every_request_refused] was kept, or the smallest request was
          refused ({!probe_refused}) *)

val held_for_person : scope:Runtime_quota_window.scope -> for_person option
(** Whether [scope] needs a person. A [Credential_rejected] or
    [Every_request_refused] noted after the scope's last answer, or a refused
    smallest request, holds the scope; the latest of them holds it and names
    the kind. A refusal noted before the last answer holds nothing. The hold
    does not follow the last refusal: a 401 reported after a newer reasonless
    refusal still holds, so the hold ends the same whatever order the reports
    arrive in. An answer noted at or after the refusal that holds
    ({!note_answered_at}, {!note_answered}) releases it, and so does a probe
    answer ({!probe_answered}). A [Refused_without_reason] neither holds nor
    releases: a 400 after a 401 leaves the scope held until an answer after
    the 401, and a 400 alone does not hold it. The last refusal alone cannot
    tell these apart once several changes are read at once, which is why the
    hold is kept apart. It only feeds the operator alert: what a Keeper
    attempt sends is decided by {!refused}. *)

val refused_at : scope:Runtime_quota_window.scope -> float option
(** When [scope] was last refused for a fact about the account
    ([Credential_rejected] or [Every_request_refused]) with no answer since.
    A [Refused_without_reason] alone gives [None]. *)

(** {2 One standing for several processes}

    As {!Runtime_quota_window.noted}. *)

type noted =
  | Refused of
      { refusal : refusal
      ; at : float
      }
  | Answered of float
  | Probe_answered of refusal * float
  | Probe_refused of
      { observed : refusal * float
      ; at : float
      }

val apply : scope:Runtime_quota_window.scope -> noted -> bool
val observe_notes : (Runtime_quota_window.scope -> noted -> changed:bool -> unit) -> unit

type held =
  { last : (refusal * float) option  (** {!refused}. *)
  ; for_person : (for_person * float) option  (** {!held_for_person}, and since when. *)
  ; answered_at : float option
  ; settled_at : float option  (** When the refusal was noted that a probe answered. *)
  }

val nothing_held : held
val held_of : scope:Runtime_quota_window.scope -> held
val adopt : scope:Runtime_quota_window.scope -> held -> unit
val join : scope:Runtime_quota_window.scope -> held -> bool

module For_testing : sig
  type snapshot

  val snapshot : unit -> snapshot
  val restore : snapshot -> unit
  (** Every scope's entry, and exactly those entries put back. Read only by
      {!Runtime_config_commit.For_testing}: test cases that share one fixture credential
      share its scope, so a refusal one case notes would change what the next
      case sends. *)
end
