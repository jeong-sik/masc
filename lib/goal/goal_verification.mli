(** Durable Goal proof requests and verdicts bound to the exact success-criterion
    revision. Pending requests never expire. Authoritative reads and mutations
    require a filesystem backend and the primary ledger; an in-process Memory
    backend cannot establish durable proof authority. Recovery mirrors may
    supply historical reads, never write authority.
    Callers hold the Goal lock before acquiring this ledger's lock when they
    bind or commit a request against the current Goal. *)

type authority_backend_error = Memory_proof_authority_unavailable

val authority_backend_error_to_string : authority_backend_error -> string

val check_authority_backend : Workspace_utils.config -> (unit, authority_backend_error) result
(** Reject backend kinds that cannot supply proof authority. Success does not
    verify the workspace root, ledger contents, or filesystem crash durability. *)

type verdict_outcome =
  | Proven
  | Refuted of { reason : string }

type verdict = {
  outcome : verdict_outcome;
  request_id : string;
  criterion : Goal_store.criterion;
  verification_run_id : string;
      (** Exact Goal-verifier attempt whose durable run record contains the
          evaluator and tool observations supporting this verdict. *)
  authority : Masc_domain.completion_authority;
      (** Typed provenance, reused from the Task completion protocol. The
          stage-2 verifier lane commits with its own run identity. *)
  evidence : string;
  recorded_at : string;
}

type confirmation = { operator_id : string; confirmed_at : string }

type completion_state =
  | Completion_idle
  | Proof_pending of { requested_at : string; request_id : string; criterion : Goal_store.criterion }
  | Proof_proven of verdict
  | Proof_refuted of verdict
  | Human_confirmed of verdict * confirmation

type record = {
  goal_id : string;
  completion : completion_state;
  submitted_evidence : Workspace_verification_store.submitted_evidence_item list;
  updated_at : string;
}

val default_record : goal_id:string -> record
(** The explicit pre-verification state: [Completion_idle]. Used to render
    goals that have no ledger row. *)

(** {1 Codecs} *)

val record_to_yojson : record -> Yojson.Safe.t
(** Historical record without a current-Goal comparison. *)

val record_of_yojson : Yojson.Safe.t -> (record, string) result
(** Strict current-schema record decoder, also used to authenticate retained
    host commit before-states. Decoding supplies no mutation authority. *)

val completion_state_of_yojson : Yojson.Safe.t -> (completion_state, string) result
(** Decode the current completion contract, including verdict provenance.
    A stale-criterion projection is not a current completion and is refused. *)

type criterion_relation = Current | Stale_criterion

val relation_for_goal : goal:Goal_store.goal -> record -> criterion_relation

type verifying_issue =
  | Missing_proof_record
  | Idle_proof_record
  | Mismatched_proof_record
  | Confirmed_proof_record

type verifying_record =
  | Current_pending of record * string * Goal_store.criterion
  | Current_verdict of record * verdict
  | Unavailable_request of verifying_issue

val classify_verifying_record : goal:Goal_store.goal -> record option -> verifying_record
(** Classify a proof read against the complete current Goal criterion. Missing,
    idle, mismatched and already-confirmed records do not establish that an
    earlier verification ended and cannot authorize a new request. The caller
    must read the record under the Goal transaction before using this result. *)

val verifying_issue_to_string : verifying_issue -> string

type confirmed_intervals = {
  creation_to_proof_seconds : float option;
  proof_to_confirmation_seconds : float option;
  confirmation_window : (float * float) option;
}

val confirmed_intervals : goal:Goal_store.goal -> verdict -> confirmation -> confirmed_intervals
(** Elapsed wall time for each independently ordered pair. The complete
    Unix-time window requires all three instants in order. Callers establish
    the current proven verdict and the operator confirmation first. *)

val record_to_yojson_for_goal :
  ?with_confirmation_timing:bool -> goal:Goal_store.goal -> record -> Yojson.Safe.t
(** Current-Goal projection. A mismatched criterion is [stale_criterion], with
    its historical completion retained under [historical_completion]. It must
    not be rendered as a current proven verdict. With [with_confirmation_timing],
    matching proof and phase also project time to proof and the operator stage.
    In the awaiting stage, [proven_at] is when the verdict was recorded.
    The persisted record uses {!record_to_yojson}. *)

(** {1 Persistence} *)

val verifications_path : Workspace_utils.config -> string
(** [{!Workspace_utils.masc_dir} / "goal_verifications.json"]. *)

(** {1 Queries}

    Reads fail LOUD: a store that does not decode is an [Error], never a
    silent "not verified yet" — a corrupt ledger must be visible as a ledger
    error to every consumer. *)

val load_records_by_goal_id_authoritative :
  Workspace_utils.config -> (record Goal_store.Goal_id_map.t, string) result
(** Bulk primary-only immutable [goal_id -> record] index for current Goal
    projections ($O(\log G)$ lookup per goal). *)

val get_record_authoritative :
  Workspace_utils.config -> goal_id:string -> (record option, string) result
(** Primary-only read for transition and reconciliation decisions. A missing
    primary with an existing mirror is an error, not an empty ledger. *)

val ledger_error_to_yojson : string -> Yojson.Safe.t
(** The explicit "ledger could not be read" marker consumers render in place
    of a verification record: [{"state": "ledger_error", "detail": …}]. *)

(** {1 Mutations} *)

type reopen_outcome =
  | Proof_unchanged of record option
  | Proof_reset of record

val reopen_goal :
  ?effects:(previous:Goal_store.goal -> Goal_store.goal -> reopen_outcome * bool -> Goal_store.transition_effects) ->
  Workspace_utils.config -> goal_id:string -> actor:string -> note:string option ->
  (Goal_store.goal * reopen_outcome * bool, string) result
(** Re-evaluates Reopen under the Goal lock, resets proof under the
    verification ledger lock, then writes the phase (queueing
    [goal_proof_reopened] in the Goal outbox ahead of any [effects] events
    in that single store revision) before releasing the Goal lock. The bool
    reports an actual phase change.
    Already-Executing preserves every existing proof and pending request. Call outside an existing Goal transaction. Verification reset followed by later Goal persistence failure may leave the proof idle; this is serialized across the two stores, not a cross-file atomic filesystem write.

    [effects] goes to {!Goal_store.transact_goal} with the locked [previous]
    Goal row: it runs only when the phase is written, and its events commit
    in that same write. *)

val mark_proof_pending :
  ?submitted_evidence:Workspace_verification_store.submitted_evidence_item list ->
  Workspace_utils.config ->
  goal_id:string ->
  criterion:Goal_store.criterion ->
  (record, string) result
(** The caller holds the Goal transaction and establishes that the Goal is
    Executing before creating or replacing a request. This low-level function
    does not check the phase or establish that earlier originals have ended.
    Persist before invoking a reviewer. The same pending criterion and exact
    submitted evidence return the identical request. Omitted evidence preserves
    the same criterion's prior snapshot, including after refutation; explicit
    evidence replaces it. A changed criterion does not inherit omitted evidence.
    Changed evidence, criterion, or refutation creates a new request identity. A proven current criterion refuses
    replacement; a historical proof for another criterion may be superseded. *)

val record_proof_verdict :
  ?before_commit:(unit -> (unit, string) result) ->
  Workspace_utils.config ->
  goal_id:string ->
  verdict ->
  (record, string) result
(** The caller holds the Goal transaction. Requires the exact pending request
    identity and criterion. [before_commit]
    runs under the proof lock after identity validation and before a new verdict
    write. It must not re-enter Goal/proof mutations. Refusal and exact replay
    never invoke it. This preserves Candle-before-proof ordering without
    snapshotting a refused stale answer. A replay of the
    identical proof/provenance payload returns the stored record without rewriting
    its original timestamp, even if delivered with a later observation time. Same-outcome verdicts from another request, run, criterion, or
    with changed evidence are conflicts. *)

val validate_state_json : Yojson.Safe.t -> (unit, string) result
(** Pure current-schema validation. Does not read, repair or write a store. *)

val record_human_confirmation : Workspace_utils.config -> goal_id:string -> verdict -> operator_id:string -> (record, string) result
(** Caller holds the Goal transaction and supplies token-bound operator identity. *)

type review_binding_error =
  | No_current_review of string
      (** An authoritative read found that the Goal is no longer Verifying,
          is missing, or has a current committed verdict. An old retry can be
          retired. *)
  | Binding_unavailable of string
      (** Goal/proof authority could not be read or the Verifying record is
          missing, idle, mismatched or already confirmed. This does not
          establish that the request ended and must not consume its retry. *)

val review_binding_error_to_string : review_binding_error -> string

val bind_review : Workspace_utils.config -> goal_id:string ->
  (Goal_store.goal * (string * Goal_store.criterion * Workspace_verification_store.submitted_evidence_item list), review_binding_error) result
(** Admit a verifier against the complete current lifecycle and exact pending
    proof under the Goal lock. Suspended Goals admit no new work. A binding
    acquired before suspension may still commit its exact ledger result. *)

val verifications_filename : string
(** The verification ledger below [<base>/.masc]. *)
