(** Private durable-execution ownership for one pipeline turn. *)

type t

(** A successful provider attempt found at the resume frontier under a
    still-[Running] root. Its owning turn can still be open, or already closed
    successfully. The boundary retains its canonical turn identity. *)
type settled_boundary

(** Total classification of what a resume found at the durable turn frontier.
    [Fresh] runs a new turn; [Active] resumes an in-progress turn/provider;
    [Settled] surfaces an already-settled turn boundary (see {!finalize_settled}). *)
type resumed =
  | Fresh
  | Active of t
  | Settled of settled_boundary

val open_turn
  :  Execution_agent_scope.t option
  -> ordinal:int
  -> (t, Error.t) result

val resume_current : Execution_agent_scope.t option -> (resumed, Error.t) result

(** Complete an interrupted [close_success] for a settled boundary: closes the
    still-open turn when the crash landed between the provider close and the turn
    close. A fully-closed turn boundary needs no further journal write. *)
val finalize_settled : settled_boundary -> (unit, Error.t) result

(** The ordinal of the owning journal turn, independent of restored counters. *)
val settled_turn_ordinal : settled_boundary -> int

val turn_ordinal : t -> int
val record_turn_ready : t -> tool_names:string list -> (unit, Error.t) result
val before_provider_attempt : t -> Binding_identity.t -> (unit, Error.t) result
val provider : t -> Execution_agent_scope.provider_attempt option

(** Persist the returned fact before response handling or provider failure
    settlement. A transient turn or a refusal before opening any provider
    attempt has no durable provider node to update. *)
val record_provider_request_provenance
  :  t
  -> Llm_provider.Completion_outcome.request_provenance
  -> (unit, Error.t) result

(** Record provenance and durably finish the active failed attempt. The
    next [before_provider_attempt] can open its successor only after success.
    Requires a durable open attempt in a fresh live pipeline. *)
val close_provider_attempt_for_retry
  :  t
  -> provenance:Llm_provider.Completion_outcome.request_provenance
  -> Execution_event.failure
  -> (unit, Error.t) result

(** Persist the canonical response after tool-name admission and before
    AfterTurn or checkpoint publication, together with what admission decided
    about it. History and recovery consume this same immutable record;
    recovery never repeats admission with new tools. Optional raw tracing owns
    the original provider blocks separately. *)
val record_provider_response
  :  t
  -> Execution_provider_response_snapshot.t
  -> (unit, Error.t) result

val provider_response : t -> (Execution_provider_response_snapshot.t, Error.t) result

(** Whether every opened invocation has a durable result. A call that was never
    opened is not seen. *)
val invocations_settled : t -> (bool, Error.t) result

val invocations
  :  t
  -> (Execution_agent_scope.invocation_authority list, Error.t) result

(** Exact settled result authority, reconstructed from persisted invocation
    nodes and ordered by their immutable planned index. An invocation without a
    durable result is left out. *)
val settled_invocations_with_results
  :  t
  -> (Execution_agent_scope.settled_invocation list, Error.t) result

val settled_invocations
  :  settled_boundary
  -> (Execution_agent_scope.invocation_authority list, Error.t) result

val settled_response
  :  settled_boundary
  -> (Execution_provider_response_snapshot.t, Error.t) result

val close_success : t -> (unit, Error.t) result
