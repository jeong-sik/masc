(** Total typed failure routing over [Agent_core.Error.t].

    Every turn-failure error maps to exactly one typed route; there is no
    [None] family and no catch-all arm. A route is an observation for telemetry
    and downstream handling; it cannot pause a Keeper or invent a wake-up
    deadline.

    Route semantics:
    - [Retry_after_observed] — a typed provider/infrastructure failure was
      observed. Carries the provider's exact [retry_after] hint when one
      exists, but does not synthesize or enforce a delay.
    - [Rotate_now] — a different runtime may succeed immediately
      (credentials, model availability, no-progress recovery hints).
    - [Exhausted_visible_alive] — deterministic failure: mechanical retry or
      rotation cannot change the outcome. The keeper keeps running and exposes
      the typed terminal observation; it does not dispatch a second LLM call.
    - [Wait_for_stated_release] — the turn request is held by a provider
      deadline (RFC-provider-path-rest §6.1). At entry all candidates wait
      and the earliest release wins. If a deadline was learned during a
      scope check, the walk can still try another candidate.

    Classification is typed-only: a quota error routes by its typed class.
    Divergence between this route and the legacy
    [Keeper_error_classify.recoverable_runtime_failure_reason] opinion is
    an explicit typed-boundary mismatch, not scheduling authority.

    Hard quota is recognized only from the typed [PaymentRequired] and
    [HardQuota] constructors. Rate-limit messages and status prose are never
    reclassified. *)

(** Which account fact the typed refusal reports. *)
type hard_quota_source =
  | Payment_refused  (** an HTTP 402 payment refusal *)
  | Provider_quota_refused
      (** a structured account quota, e.g. a spent usage window *)

val http_quota_source : status:int -> hard_quota_source
(** For a refusal already classified as a hard quota, only status 402
    establishes a payment refusal. This does not classify arbitrary responses. *)

(** Typed class of the observed retryable provider/runtime failure. *)
type retry_class =
  | Rate_limited
      (** soft 429 throttle; declared runtimes remain eligible. A 429 that
          states no wait may also be a spent usage window: when the provider
          declares [usage-read], the Keeper walk reads it once, as after
          [Authorization_refused], and a spent window rests the scope until
          its stated reset. *)
  | Hard_quota of hard_quota_source
      (** account-level quota or balance exhaustion: an HTTP 402 payment
          refusal, or a provider's typed hard-quota failure. The payload says
          which of the two refused. *)
  | Provider_capacity
      (** the provider refused for its own capacity: an HTTP 529 overload,
          a provider [CapacityExhausted] pool, or the MASC envelope that
          carries one. A fact about the attempted candidate, like a server
          error. *)
  | Empty_completion of { stop_reason : Llm_provider.Types.stop_reason }
      (** provider completed the request with no thinking, text, or tool calls;
          the typed stop reason remains available to scheduling policy and
          telemetry, and the model observed the input *)
  | Server_error  (** typed server failure / provider unavailable *)
  | Network_transient  (** transport-level network failure *)
  | Connection_not_opened
      (** the connection to the candidate's host did not open, so the request
          was not sent ([Candidate_fault.Not_sent], provider [Connect_failed]).
          Kept apart from [Network_transient], which may have been sent. *)
  | Provider_timeout  (** provider or transport deadline expiry *)
  | Local_admission_timeout
      (** the wait expired in MASC's own permit queue or local capacity gate,
          before anything reached the provider
          ([Candidate_fault.Local_admission]) *)

val hard_quota_source : Agent_core.Error.t -> hard_quota_source option
(** [None] for errors outside the typed hard-quota family. Within it the
    original HTTP status distinguishes payment from a structured quota.
    Only [Provider_quota_refused] can call for a usage read. *)

val core_error_is_hard_quota : Agent_core.Error.t -> bool
(** True only for the typed [PaymentRequired] and provider [HardQuota]
    constructors ({!hard_quota_source} is [Some]). Free-form messages and
    numeric status codes are ignored. *)

val core_error_is_model_absent : Agent_core.Error.t -> bool
(** [true] only for the typed model-absence constructors — an API-side
    [Retry.NotFound] and a provider [Error.NotFound] — the same facts the
    route already rotates as {!rotate_class}[ Model_unavailable].

    Deliberately not classified here: a retirement announced only inside a
    400 refusal body ([Api (InvalidRequest { reason = Unknown_invalid_request })] —
    the live ollama-cloud shape "model was retired at ...", 2026-10-07 audit
    F-02). That fact exists only in free-form provider prose; no
    machine-readable signal names it, and prose is never matched. Such a
    refusal is still permanent for the unchanged request — it stays out of
    retry candidacy through [Agent_core.Error.is_retryable] — but it cannot be
    typed as model-absent at this boundary. *)

(** Why a different runtime is tried in the same turn. *)
type rotate_class =
  | Auth_failed
      (** HTTP 401: this runtime's credential is invalid; other runtimes may
          use a different credential scope *)
  | Authorization_refused
      (** HTTP 403: the provider accepted who is calling and refused the
          account. The status alone does not say why: a spent subscription
          window (Kimi For Coding answers its 5-hour limit this way), a
          missing entitlement, a client the plan does not admit, or a
          suspended account. The status rests nothing. When the provider
          declares [usage-read], the Keeper walk reads it once
          ({!Runtime_provider_usage_read.read_after_account_refusal}) and a
          spent window rests the scope until its stated reset; otherwise the
          refusal leaves no evidence, as for [Auth_failed]. *)
  | Model_unavailable  (** model/endpoint not found on this runtime *)
  | Resumable_cli_session  (** CLI session can resume on a recovery lane *)
  | Candidates_filtered  (** candidate set emptied after cycles *)
  | Runtime_exhausted  (** generic whole-runtime exhaustion *)
  | No_progress_empty
  | No_progress_thinking_only
  | No_progress_truncated
      (** accept-rejections carrying a no-progress recovery hint: the response
          was empty, thinking-only, or cut at [MaxTokens] after the
          continuation on this runtime did not deliver; a different model may
          make progress *)
  | Refusal_body_not_received
      (** the provider refused and the body naming the cause did not arrive
          before the caller's window closed
          ({!Llm_provider.Retry.Refusal_body_not_received}); the lane moves
          to its next candidate, the refusal's reason being unread rather
          than determinate *)
  | Admission
      (** this binding's own pre-dispatch admission refused the prepared
          request (RFC-one-slot-fault-judgment-for-every-walk.md §3.2:
          [InputCapacity], [Json_parse_error] and a [Retry.Attempt_rejected]
          policy refusal — a reasoning-effort ladder, an explicit disable —
          are all [Admission], a fact about this candidate's binding, not the
          request), as is an official-client task reference this candidate's
          client cannot carry, or a continuation bound to another candidate's
          runtime ({!Keeper_official_client_session_refusal.Next_candidate}); the
          driver's [attempt_rejected_should_try_next] /
          [candidate_access_should_try_next] /
          {!Keeper_official_client_session_refusal.should_try_next} move the
          lane to its next declared candidate, and the route names that
          rotation *)
  | Provider_reported_failure
      (** the provider itself reported a structured failure for this attempt
          ([Llm_provider.Error.ProviderReportedError]: a CLI-adapter turn
          failure, an RPC error, or a post-activity context-window report).
          The fact is scoped to this candidate's attempt, where
          [Runtime_attempt_fsm.should_try_next] already rotates on
          every [Http_client.ProviderFailure] kind, so a route that called
          this terminal disagreed with the walk that already moves on
          (task-1642) *)
  | Request_refused
      (** the provider refused this request body without a machine-readable
          reason, or with a size status
          ({!Llm_provider.Retry.Unknown_invalid_request},
          {!Llm_provider.Retry.Request_body_refused_by_provider}). Another
          declared candidate may accept the same semantic input, and the
          driver's [attempt_rejected_should_try_next] moves the lane there in
          the same turn *)
  | Provider_wire_defect
      (** the bytes that arrived broke the provider's declared wire format
          ([Malformed_payload], [Unknown_event], [Oversized_payload]). The
          same path sends the same bytes again; the next candidate is a
          different provider attempt, and
          [Runtime_attempt_fsm.should_try_next] rotates on every
          [Http_client.ProviderFailure] kind *)
  | Server_error_not_transient
      (** a 5xx the provider marked as not transient. The same path answers
          the same way; the walk rotates on every 5xx *)
  | Context_window_exceeded
      (** the request did not fit this binding's context window
          ({!Llm_provider.Candidate_fault.Binding} [Window]). A later
          candidate with a larger window can serve the same turn, so the
          walk moves on and the route rotates with it (#38984). Its label
          stays ["context_overflow"]. *)

(** What the driver had observed of tool effects when it fenced a provider
    attempt. Only the two dispositions that fence an attempt appear here:
    [No_effect_observed] never fences (it routes to [Contract_violation]).
    Carried on the route because the two answer differently to
    {!response_observed}: an attempted effect is a model answer, an
    unavailable observation is set before any answer (#32956 review). *)
type fence_disposition =
  | Fenced_effect_attempted
      (** a dynamic tool handler was entered; another candidate could
          duplicate the effect *)
  | Fenced_observation_unavailable
      (** the adapter cannot prove whether an effect was attempted; the
          claude-code lane sets it on spawn, the codex lane when the turn
          input could not be written *)

(** Typed terminal classes that mechanical retry or rotation cannot change. *)
type terminal_class =
  | Deterministic_request
      (** a request body that did not parse, or an input past a declared
          serving bound; no candidate accepts it *)
  | Session_claim_refused
      (** an official client refused its durable session before provider
          dispatch: a held recovery that requires explicit operator
          resolution, a claim another turn of this process still holds, or a
          Gate continuation or task reference bound to a vendor session that
          no longer matches
          ({!Keeper_official_client_session_refusal.Stop_lane}). Every
          candidate of the turn meets the same session. *)
  | Transcript_refused
      (** the turn's history was refused before provider dispatch: its tool
          transcript is incomplete or structurally broken, so no request
          carried the turn's input *)
  | Contract_violation
      (** completion/progress contract rejections without a recovery hint,
          max-tokens ceiling violations, internal contract rejections *)
  | Protocol_error  (** MCP protocol failures *)
  | Config_mismatch  (** invalid/missing configuration or API key *)
  | Provider_integration
      (** provider response unparseable / unknown variant / provider-terminal
          / a non-transient server error whose code is outside the 5xx class *)
  | Unmodeled_empty_completion
      (** The provider answered with an empty turn and an unknown stop token.
          The response was observed, but its recovery contract is unknown: no
          same-path retry or candidate rotation is inferred. *)
  | Terminal_effect_dependency_unavailable
  | Terminal_effect_policy_rejection
  | Terminal_effect_runtime_failure
  | Terminal_effect_workflow_rejection
  | Terminal_effect_operator_cancelled
  | Provider_attempt_effect_fenced of fence_disposition
  | Tool_correction_lost of fence_disposition
  | Internal_opaque
      (** unhandled internal exceptions, serialization/io/orchestration/agent
          family errors; the failure stays visible while the keeper remains
          alive *)

type error_boundary =
  | Masc_execution
  | Agent_core_execution
(** Actual producer boundary supplied by the caller. Ambiguous agent-core constructors
    such as [Config] and [Internal] do not carry their own origin. *)

type route =
  | Retry_after_observed of
      { retry_class : retry_class
      ; retry_after : float option
        (** typed provider hint, seconds; [None] when the provider gave
            none. The value is preserved rather than clamped or replaced. *)
      }
  | Rotate_now of { rotate : rotate_class }
  | Exhausted_visible_alive of { terminal : terminal_class }
  | Wait_for_stated_release of
      { release_at : float
      ; waiting_on : string
      }

val route_of_error
  :  ?has_backup_candidates:bool
  -> boundary:error_boundary
  -> Agent_core.Error.t
  -> route
(** Total over every [core_error] class. The caller supplies the actual execution
    boundary. When [has_backup_candidates = true] (default [false]), a
    per-candidate [Official_client_recovery_required] refusal routes to
    [Rotate_now { rotate = Admission }] so the lane walk can try backup
    candidates, falling back to
    [Exhausted_visible_alive { terminal = Session_claim_refused }] when no
    backup candidates remain. A key that a candidate's account declares and
    this host does not have rotates the same way, and is [Config_mismatch] on
    the last candidate. MASC-internal typed envelopes are decoded only at
    [Masc_execution], except [Terminal_effect_failed], the two effect fences
    ([Provider_attempt_effect_fenced], [Tool_correction_lost]),
    [Runtime_connection_closed],
    [Official_client_recovery_required],
    [Provider_paths_waiting],
    and a process-local MASC-carried [Accept_rejected] with no usable progress,
    an empty response shape, and [MaxTokens]. Those exact MASC-owned observations cross the live
    AGENT_CORE boundary and retain their typed routes there. Other accept
    rejections, including plain or foreign-carried serialized messages, remain
    boundary-specific. No arm returns "no route". *)

val max_retry_after_s : float
(** Declarative ceiling (24h = 86_400.0s) applied to any provider-supplied
    [Retry-After] wait hint so a misparsed Unix-epoch timestamp or runaway
    header can never park a Keeper indefinitely. *)

val usable_retry_after : float option -> float option
(** The provider hint that names a wait: present, finite, above zero, clamped
    to {!max_retry_after_s}. A
    hint that is absent, zero, negative, infinite or NaN names none, and every
    reader of a hint answers from this one rule — the candidate's rate limit
    ([Runtime_candidate_backpressure_state.note_rate_limit]) stays until a
    success, {!path_rest_sec} rests the class's own
    default for it, {!route_resumes_on_same_path} refuses to resume a quota on
    it, and the driver records a quota it cannot date as observed rather than
    planting a window that is already over. *)

val path_rest_sec :
  cap_sec:float -> retry_class:retry_class -> retry_after_hint:float option -> float
(** How long a path rests after it answered [retry_class]
    (RFC-provider-path-rest). A usable provider hint rests that long, at
    least one second. Without one (absent, zero, negative, NaN), [Hard_quota]
    rests [cap_sec] and every other class rests
    {!Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec}. The
    fallback is clamped to [cap_sec]. A usable provider hint is preserved
    even when it exceeds that fallback cap. The keeper cadence is not an input. *)

val route_kind_label : route -> string
(** Stable telemetry label: ["retry_after_observed" | "rotate_now" |
    "exhausted_visible_alive" | "wait_for_stated_release"]. *)

val route_class_label : route -> string
(** The route's class label ([retry_class_label] / [rotate_class_label] /
    [terminal_class_label], or ["provider_paths_waiting"] for
    [Wait_for_stated_release]). *)

val response_observed : route -> bool
(** Whether the provider answered the request that carried the turn's input,
    so that what failed is the answer or what the turn did with it, not the
    delivery of the input. A Gate continuation that fails on such a route has
    already shown the model its replay evidence; the heartbeat settles the
    approval instead of carrying the same evidence into the next cycle
    (#32956: one approval rode 24 turns in 51 minutes, every turn ending at
    [MaxTokens]).

    [true]: [Empty_completion], the three [No_progress_*] rotations (the
    accept gate rejected an answer), [Contract_violation] (a proven
    pre-effect tool failure, or an effect fence with no effect observed), the five
    [Terminal_effect_*] classes (a tool the model called failed terminally),
    and the two effect fences with [Fenced_effect_attempted] (a tool handler
    was entered, so the model had answered).

    [false]: every other [Retry_after_observed] class, every other rotation,
    [Wait_for_stated_release] (the turn was not sent),
    [Session_claim_refused], [Transcript_refused], every other unlisted
    terminal class, and the two
    effect fences with
    [Fenced_observation_unavailable], which the lanes set before any answer.
    [Unmodeled_empty_completion] is [false]: an empty wire reply with an unknown
    stop reason does not prove that the model observed the turn's input or its
    replay evidence. It may be an unmodeled overflow or request refusal, so its
    continuation must remain unsettled.
    [Internal_opaque] is [false] although it also holds an accept rejection
    without a no-progress hint: the route cannot tell that apart from an
    unhandled exception, so the evidence keeps its wake. *)

val route_is_stall : route -> bool
(** Whether the failure is one only the clock heals, where running the same
    input again is the natural answer and no rest, rotation or operator is
    involved: [Network_transient], [Connection_not_opened] and
    [Provider_timeout]. Every route that carries the provider's own statement
    about when it recovers, every rotation and every terminal route is
    [false]. A [Provider_timeout] also covers a wall-clock deadline, not only a
    silent stream, because the route does not keep the timeout phase. *)

val route_connection_not_opened : route -> bool
(** Whether the host could not open a connection to the provider, so the
    request was not sent: [Connection_not_opened] only. [Network_transient]
    opened a connection and may have sent the request, and
    [Local_admission_timeout] is MASC's own queue, not the host's network.
    Every other route is [false]. *)

val route_resumes_on_same_path : route -> bool
(** Whether a failure passes with time on the path that answered it, so a chat
    operation whose last candidate failed after saving tool results continues
    on that same path.

    [true]: [Rate_limited], [Provider_capacity], [Empty_completion] with
    [EndTurn], [MaxTokens], or [StopSequence], [Server_error],
    [Network_transient], [Connection_not_opened], [Provider_timeout],
    [Local_admission_timeout], [Wait_for_stated_release] (a provider-stated
    release time), and
    [Hard_quota] with a usable reset hint (positive, not NaN). The
    empty-completion reasons resume a direct operation once so its saved tool
    results are not discarded; another resume still requires a newly saved
    tool result. An accept rejection with
    no usable progress, an empty response shape, and [MaxTokens] uses this same
    empty-completion route when the SDK preserves the authoritative terminal.
    Blank, thinking-only, and partial-content rejections retain their rotations.

    [false]: [Empty_completion] with [Refusal], [ContentFilter],
    [RepetitionTruncation], [StopToolUse], [PauseTurn], [Compaction],
    [ContextWindowExceeded], [UnmatchedToolCalls], or [Unknown _]. The first
    three are deterministic for the same input, matching
    [Refusal_body_not_received]. [PauseTurn] and
    [Compaction] need the provider's assistant response to continue; an empty
    completion error carries no such response, so replaying its pre-response
    checkpoint is not a valid continuation. [Hard_quota] without a reset,
    every rotation, and every terminal class are also [false]. How long the
    path rests is not read here: the chat lane's wait follows the rest recorded
    on the path. *)
