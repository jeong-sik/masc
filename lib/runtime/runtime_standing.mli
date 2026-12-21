(** The standing the Quotas now tab shows for a runtime and for an account
    (RFC quotas-says-who-works-what-is-usable-and-when-limits-free, D4).

    The Keeper walk orders by candidate observations, the scope's
    quota window and the model pool in the usage report. This view also
    reads the credential refusal table. The proved [Runtime_standing_laws]
    decides the state from these inputs. Nothing here holds a candidate. *)

type standing = float Runtime_standing_laws.standing

type scope_reading
(** One read of what holds for a quota scope at [now]: its account facts,
    its rest and the usage report. Every runtime of the scope in one response reads the same one. *)

val read_scope :
  now:float -> key_missing:bool -> scope:Runtime_quota_window.scope -> scope_reading
(** [key_missing] is the credential state the caller derived (no key, or no
    credential declared at all).

    From the scope refusal table, a refused credential and a refused
    smallest request are account facts; a refusal without a reason alone is
    not.

    A quota window entry without a stated reset (a refusal, or a usage read
    that found the window spent) is an account fact. Here it ends with the
    entry: at the fallback cap, or when the scope answers. RFC D4 keeps it
    until the scope answers; that needs the scope refusal table A5 and A1
    widen, and this read moves to it then. *)

val usage : scope_reading -> Runtime_provider_usage_window.scope_state
(** The usage snapshot used for all model pool decisions in this reading. *)

type runtime_reading =
  { standing : standing
  ; last_answered : Runtime_candidate_backpressure.answered option
  ; rate_limit : Runtime_candidate_backpressure.rate_limit option
  ; failed_attempt : Runtime_candidate_backpressure.failed_attempt option
  ; quota_rest : Runtime_quota_window.spent option
  ; credential_refused_at : float option
  }

val reader :
  now:float -> rest_sec:(retry_after:float option -> float) ->
  (key_missing:bool -> scope:Runtime_quota_window.scope ->
   Runtime_candidate_backpressure.candidate -> runtime_reading)
(** Create a reader for one response on a single domain. Each scope's quota window and
    refusal are read once, while each runtime supplies its own key state.
    A row's rate evidence, failure and answer share one candidate read.
    Separate stores do not form a transaction. *)

val runtime :
  now:float -> rest_sec:(retry_after:float option -> float) -> scope_reading ->
  Runtime_candidate_backpressure.candidate ->
  standing * Runtime_candidate_backpressure.answered option
(** The runtime's standing and its last answer, from one read of its cell.
    [rest_sec] is the Keeper walk's rate-limit rest
    ([Keeper_turn_driver.rate_limit_rest_sec]); the state is defined by the
    class that walk gives the candidate. *)

val account : now:float -> scope_reading -> standing list -> standing option
(** The account's standing from the standings of its runtimes read in the same
    response. [None] when it has no runtime. *)

val next_change :
  now:float -> rest_sec:(retry_after:float option -> float) ->
  scope:Runtime_quota_window.scope -> Runtime_candidate_backpressure.candidate ->
  float option
(** The earliest end of the rests that hold the runtime at [now] — its scope's,
    its model pool's and its rate limit's, the throttle floor included. Before it the
    runtime's standing does not change without a new observation; with
    [None] it does not change until one comes. *)

val to_json : standing -> Yojson.Safe.t
(** [{ "state", "cause", "until", "until_by" }]. [state] is one of
    [blocked_account], [deferred], [blocked], [verified], [unverified].
    [cause] names why a runtime is blocked or deferred and is [null]
    otherwise: [rate], [window], [payment], [credential], [provider],
    [connection], [request] or [key_missing]. [until] is the end of the
    latest rest that holds it and [until_by] who set that time, [provider]
    or [masc]; both are [null] without a rest. *)

val answered_to_json : Runtime_candidate_backpressure.answered option -> Yojson.Safe.t
(** [null], or [{ "started_at", "at" }]; [started_at] is [null] when the
    attempt's start is unknown. *)
