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
    - the runtime list shows [Credential_rejected];
    - the runtime standing ({!Runtime_standing}) blocks the account on
      [Credential_rejected] and on [Every_request_refused];
    - the media reader order puts a runtime whose scope {!refused_at} names
      after the others ([Runtime_agent]);
    - a Keeper attempt on a scope noted [Refused_without_reason] or
      [Every_request_refused] sends the smallest request before its own, and
      does not send its own while that one is refused. The Keeper lane order
      does not read it.

    An entry stays until a call on the same scope gets an answer; the moment
    it was noted is returned with it, so a reader sees how old the
    observation is. The table lives in process memory. *)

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
(** Clear only refusals observed by the time the call answered. Keep the
    latest finite answer for this live scope to ignore delayed refusals. *)

val refused : scope:Runtime_quota_window.scope -> (refusal * float) option
(** [scope]'s last refusal with no answer since, and when it was noted. *)

val probe_answered : scope:Runtime_quota_window.scope -> refusal * float -> unit
(** Clear only the observation returned by {!refused} before the probe.
    A sibling's later refusal survives even if its kind and timestamp match.
    A strictly older refusal cannot reinstate the settled observation. *)

val probe_refused : scope:Runtime_quota_window.scope -> at:float -> refusal * float -> unit
(** Promote that same observation to [Every_request_refused] only if it
    still holds when the probe finishes. *)

val refused_at : scope:Runtime_quota_window.scope -> float option
(** When [scope] was last refused for a fact about the account
    ([Credential_rejected] or [Every_request_refused]) with no answer since.
    A [Refused_without_reason] alone gives [None]. *)

module For_testing : sig
  type snapshot

  val snapshot : unit -> snapshot
  val restore : snapshot -> unit
  (** Every scope's entry, and exactly those entries put back. Read only by
      {!Runtime.For_testing}: test cases that share one fixture credential
      share its scope, so a refusal one case notes would change what the next
      case sends. *)
end
