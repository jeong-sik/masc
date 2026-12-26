(** Process-local backpressure evidence per runtime candidate.

    A coarse HTTP 429 / provider rate limit names no credential scope, so it
    is held by the attempted runtime alone and read as ordering evidence by
    the lane walk: a candidate under backpressure
    is demoted behind its lane siblings, never excluded. A usable Retry-After
    is a time the provider stated, and a walk does not call the candidate
    inside it: an Exact-output walk returns it as held, and a Keeper walk leaves it
    uncalled while a sibling can be called (RFC-provider-path-rest 6.1). A server error,
    provider capacity refusal, network failure or timeout is held the same way until the candidate
    answers. A connection that did not open sent nothing and is not held
    (RFC-one-slot-fault-judgment-for-every-walk §3.6). The observation cell lives on the materialized
    runtime; frozen attempts retain the same cell, and the runtime catalog
    owns its lifetime. *)

type rate_limit = Runtime_candidate_backpressure_state.rate_limit =
  | Unknown_scope_rate_limit of { noted_at : float; retry_after : float option }

type attempt_failure = Runtime_candidate_backpressure_state.attempt_failure =
  | Server_error
  | Provider_capacity
  | Network_transient
  | Provider_timeout

type recorder = Runtime_candidate_backpressure_state.recorder

val keeper_recorder : keeper_name:string -> recorder
(** The Keeper a walk runs for, as the recorder of the failures it sees. *)

val same_recorder : recorder -> recorder -> bool

val recorder_keeper_name : recorder -> string
(** The Keeper whose walk recorded the failed attempt. *)

type failed_attempt = Runtime_candidate_backpressure_state.failed_attempt =
  | Failed_attempt of { noted_at : float; failure : attempt_failure; recorded_by : recorder }

type candidate_backpressure = Runtime_candidate_backpressure_state.candidate_backpressure =
  { rate_limit : rate_limit option
  ; failed_attempt : failed_attempt option
  }

type candidate_binding =
  | Resolved_http_binding of Agent_core.Binding_identity.t
  | Http_binding_unavailable of string
  | Official_client_binding
  | Antigravity_pool_binding of Runtime_schema.Antigravity_pool.t
(** HTTP identity construction failure retains its reason separately from a
    native official client, which has no HTTP identity by design. *)

type candidate
(** One materialized dispatch identity and its process-local observation. The
    runtime catalog owns its lifetime; frozen attempts retain the same cell. *)

val create_candidate : binding:candidate_binding -> candidate
(** An unavailable binding still owns an isolated observation cell and does
    not introduce a dispatch gate, but cannot prove continuity on reload. *)

val same_candidate_binding : candidate -> candidate -> bool
(** Equality includes the candidate's frozen model pool. Unresolved HTTP
    identities never establish continuity. Official-client dispatch also
    depends on the caller's provider, account, model and binding checks. *)

val same_published_candidate : candidate -> candidate -> bool
(** The catalog retained the same observation cell and the same binding.
    Two wrappers may share the cell across a pool edit. *)

val antigravity_pool : candidate -> Runtime_schema.Antigravity_pool.t option
(** The declared pool of an explicit model on an authenticated Antigravity
    host. All other candidates lack this source of model-specific limits. *)

val preserve_observation : previous:candidate -> current:candidate -> candidate
(** Called only after the catalog checks that the dispatch target and
    account match. Keep real host observations across model pool edits,
    while each attempt retains the pool it was assigned. *)

val note_rate_limit : candidate:candidate -> retry_after:float option -> unit
(** Record coarse HTTP/Provider rate-limit evidence for this attempted runtime
    only. Overlapping refusals preserve each still-binding provider wait.
    Siblings sharing a credential are not marked exhausted. *)

val note_rate_limit_at :
  noted_at:float -> candidate:candidate -> retry_after:float option -> unit
(** As {!note_rate_limit}, with the time the refusal was observed.
    Nonfinite observation times are ignored. *)

val note_failed_attempt :
  candidate:candidate -> failure:attempt_failure -> recorded_by:recorder -> unit
(** Record that this attempted runtime failed without answering, seen by the
    walk of [recorded_by]. A failure has no expiry. Its observation time
    must survive the latest clearing boundary, even on a publication retry.
    The recorder can try it in place on the next cycle. Other walks demote it. *)

val note_failed_attempt_at :
  noted_at:float -> candidate:candidate -> failure:attempt_failure -> recorded_by:recorder -> unit
(** As {!note_failed_attempt}, using the time the failure was observed.
    Use the same host clock as {!mark_attempt_started}. A failure at the
    exact start of a successful attempt survives. Nonfinite observation
    times are ignored. *)

val mark_attempt_started : unit -> float
(** Capture host wall time before executing a candidate attempt. *)

val retry_floor_released :
  now:float -> floor:float -> noted_at:float -> candidate:candidate -> bool
(** Whether the retry minimum has elapsed or a successful attempt
    started strictly after [noted_at]. A shorter provider wait can
    expire without either fact becoming true. *)

val note_candidate_success : candidate:candidate -> started_at:float -> unit
(** Clear rate-limit and failed-attempt evidence that predates the answering
    attempt. An in-flight answer leaves newer and same-time evidence intact.
    The answer is kept as the candidate's last answer in the same update,
    unless the cell holds one that answered later. *)

val note_unstarted_answer : candidate:candidate -> unit
(** Keep an answer whose attempt start is unknown as the last answer. It
    clears no evidence: nothing says the evidence predates it. *)

val note_candidate_success_at :
  answered_at:float -> candidate:candidate -> started_at:float -> unit
val note_unstarted_answer_at : answered_at:float -> candidate:candidate -> unit
(** Use the provider result time in Unix seconds, captured before reporting. *)

type answered =
  { started_at : float option
  ; at : float  (** when the answer was observed *)
  }

val candidate_backpressure : now:float -> candidate:candidate -> candidate_backpressure option
(** The evidence the walks read, [None] when the cell holds none. A Keeper
    walk only orders on it; an Exact-output walk also holds a candidate inside
    its usable Retry-After.
    The latest active deadline takes precedence, with its original observation
    time and duration. A newer undated limit remains after that deadline.
    A passed wait still dates the last refusal, so an older undated refusal
    cannot reinstate a local rest.
    No-hint rate limits and failed attempts have no invented deadline. *)

val rate_limits : now:float -> candidate:candidate -> rate_limit list
(** The longest active provider wait and the latest undated refusal when
    present, read together. The latter can set a later Keeper retry time
    without inventing a provider deadline. *)

val standing_evidence :
  now:float -> candidate:candidate -> candidate_backpressure * answered option
(** {!candidate_backpressure} and the last answer, read in one step. The
    dashboard tracks the provider expiry even when a later local floor
    controls the displayed release. Process memory only. *)

(** A wait the provider asked for with a Retry-After. *)
type provider_wait =
  { noted_at : float
  ; seconds : float
  }

(** Immutable observation of one candidate. Reuse it to derive both the
    standing evidence and the effective release without rereading the cell. *)
type observation =
  { backpressure : candidate_backpressure
  ; waits : provider_wait list
        (** The later deadline first, and noted earlier than those behind it. *)
  ; cleared_before : float option  (** When the last attempt that answered had started. *)
  ; answered : answered option
  }

val observe_at : now:float -> candidate:candidate -> observation
(** What the cell holds at [now], without the waits that have passed by then.
    It changes nothing, so [now] may be a later time. *)

val rate_deadline :
  now:float -> candidate:candidate -> rest_sec:(retry_after:float option -> float) ->
  (float * Runtime_standing_laws.until_by) option
(** Latest active deadline for the Keeper path. A dated wait ends at the
    provider time. Only an undated refusal needs the local floor. *)

val release_evidence :
  rest_sec:(retry_after:float option -> float) -> observation ->
  candidate_backpressure * answered option
(** The rate evidence for the later deadline, with the failure and answer
    from that same observation. A tie keeps the provider. *)

(** {2 One standing for several processes}

    As {!Runtime_quota_window.noted}. *)

type noted =
  | Rate_limited of { noted_at : float; retry_after : float option }
  | Attempt_failed of { noted_at : float; failure : attempt_failure; recorded_by : recorder }
  | Answered of answered

val apply : candidate:candidate -> noted -> bool
val observe_notes : (candidate -> noted -> changed:bool -> unit) -> unit

val nothing_observed : observation
val held_of : candidate -> observation
val adopt : candidate:candidate -> observation -> unit
val join : candidate:candidate -> observation -> bool

val install_rest_observer : (unit -> unit) -> unit
(** Install a process-local callback notified whenever candidate backpressure,
    the last answer, quota-window rest state or a credential refusal is
    recorded or cleared. *)

val notify_rest_recorded : unit -> unit
(** Invoke the currently installed rest observer, if any. *)
