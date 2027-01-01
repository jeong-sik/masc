(** Workspace_goals — Goal-management MCP tool handlers.

    Reachable from {!Tool_workspace.dispatch_for_credential} and
    {!Tool_workspace.dispatch_for_keeper} for goal list, upsert, and
    transition operations. Goal data is persisted via {!Goal_store};
    this module owns parsing, validation, and response shapes. *)

(** [handle_goal_list ctx args] handles [masc_goal_list].
    Optional filter: [phase] (executing / verifying / awaiting_confirmation / completed / dropped).
    Returns the goal list with a rollup summary. A row is short (id,
    criterion_revision, title, priority, phase, created_at, updated_at) unless
    [detailed] is true. [goal_id] reads that one Goal's whole row: an unknown
    id is [not_found] and a [goal_id] together with [phase] is a validation
    error. [expected_workspace] requests a checked single-ID read. Only a
    unique row or a confirmed absence carries [metadata.goal_lookup] with
    the checked workspace, exact ID and [found] flag. *)
val handle_goal_list
  :  tool_name:string
  -> start_time:Tool_timing.started
  -> Workspace_types.context
  -> Yojson.Safe.t
  -> Tool_result.result

(** The rows [masc_goal_list] gives for these Goals when it reads them whole:
    the stored Goal with its verification, criterion review and measurement. *)
val goal_list_whole_rows
  :  Workspace.config
  -> Goal_store.goal list
  -> Yojson.Safe.t list

(** [handle_goal_upsert ctx args] handles [masc_goal_upsert] —
    create-or-update a goal record. An optional [expected_workspace]
    precondition is checked before reading or mutating the Goal store.
    [if_absent:true] refuses an existing ID or trimmed alias under the Goal
    lock instead of updating it. [expected_goal] updates an existing ID only
    when its editable fields and lifecycle still match the caller's read.
    Explicit empty criterion strings are
    preserved for the store's locked effective-condition validation; omission
    retains the stored field. Validates priority and rejects lifecycle
    fields, which belong to [masc_goal_transition]. Lifecycle field errors are
    reported via the dedicated
    [goal_upsert_lifecycle_error] formatter. A committed write remains successful
    if a subsequent event append fails. [event_recordings] reports each snapshot,
    criterion-induced phase event and exact due-date/priority edit event as
    [recorded] or [failed]; a failed entry
    carries the attempted payload and error. Cancellation still propagates.
    Those rows name [actor], the caller the entry point resolved. *)
val handle_goal_upsert
  :  actor:Goal_event_row.caller
  -> tool_name:string
  -> start_time:Tool_timing.started
  -> Workspace_types.context
  -> Yojson.Safe.t
  -> Tool_result.result

(** The answer to a Goal write whose entry point could not tell whether the
    caller's credential belongs to a Keeper: an internal error naming why,
    with nothing written. *)
val refuse_unresolved_actor
  :  tool_name:string
  -> start_time:Tool_timing.started
  -> string
  -> Tool_result.result

(** Record an explicit Goal measurement with evidence for the current
    success-criterion revision. This does not certify completion. The
    ledger's [measured] row names [actor]. *)
val handle_goal_measure
  :  actor:Goal_event_row.caller
  -> tool_name:string
  -> start_time:Tool_timing.started
  -> Workspace_types.context
  -> Yojson.Safe.t
  -> Tool_result.result

(** [handle_goal_transition ctx args] handles
    [masc_goal_transition]. [goal_id] must occur once and match the exact,
    nonblank identifier without surrounding whitespace. Required arg: [action] (one of
    {!Goal_phase.Public_action.all}). [request_complete] moves an executing
    Goal to [Verifying]. Repeating it while a proof remains pending preserves
    the idempotent [Already] response and emits a fresh verifier scan wake;
    verifier verdicts are not public actions.

    [pause]/[block] commit a suspension with its previous live state;
    [resume]/[unblock] restore that state and explicitly wake verification
    when restoring [Verifying]. These decisions and their audit intents hold
    the Goal lock. Linked Tasks and Keeper turns are unaffected.

    [drop] is refused unless [note] says why, after trimming. The note
    becomes the Goal's review note and the reason each cancelled Task's
    author is told. It decides against the current Goal under its store lock
    and commits the phase and audit intent together. A committed cancellation
    remains a success when effect delivery is deferred; [effect_delivery]
    reports that separately. A repeated drop preserves the original Goal and drains the
    pending outbox without duplicating its event or verifier cancellation.

    [request_complete] and [reopen] also commit the phase and its audit intent
    in one Goal write and report [effect_delivery]. When the audit ledger
    refuses the append, the transition remains a success and the intent stays
    in the outbox: the maintenance pass or a later Goal transition delivers it
    once. So does a repeated [reopen], which reports [effect_delivery] again.
    A [reopen] that resets a proof queues its archive row ahead of its phase
    row in that same write.

    Every phase row names [actor], the caller the entry point resolved from
    the path the call came through. *)
val handle_goal_transition
  :  actor:Goal_event_row.caller
  -> tool_name:string
  -> start_time:Tool_timing.started
  -> Workspace_types.context
  -> Yojson.Safe.t
  -> Tool_result.result
(** Repeating request_complete also retains an explicit actor-bound linked
    verifier retry when the old attempt is definitely settled. Unknown or
    active dispatch grants no retry. Publication failure is reported, rather
    than treating the scheduling wake as durable retry authority. *)

type verifier_decision =
  | Proof_proven
  | Proof_refuted of { reason : string }

type proof_reconciliation =
  | No_committed_proof
  | Reconciled of Goal_phase.t
  | Reconciliation_not_needed of Goal_phase.t

val verifier_authority : Masc_domain.completion_authority
(** The fixed authority of the Goal verifier: every proof verdict it commits
    and every stalled-review notice it posts carries this value. It is built
    inside the application boundary and is never read from a caller. *)

(** A step a caller of a Goal transition supplies. It runs under the Goal lock
    after the transition was checked and before anything is written for it.
    [Error] refuses the transition: nothing is written and the caller gets the
    message. This module does not know what a step does. *)
type proof_step = Goal_store.goal -> Goal_verification.verdict -> (unit, string) result

type confirmation_step =
  Goal_store.goal
  -> Goal_verification.verdict
  -> Goal_verification.confirmation
  -> (unit, string) result

(** Commit one verdict from the application-owned Goal verifier. The fixed
    [verifier_exact] authority is constructed inside this boundary; callers
    cannot supply or impersonate it. The ledger commit precedes any phase
    write, and a stale/non-pending verdict is refused. An exact replay after
    the target phase committed returns success without rewriting state or
    repeating phase events. A bound result arriving during
    a suspension of [Verifying] only commits its exact ledger result, with
    Candle-before-proof ordering. The suspension and its restore state remain
    unchanged; phase progression and its phase events wait for resume.

    [before_proof_commit] runs for a [Proof_proven] verdict that moves the
    Goal, after the criterion and phase checks and before the verdict reaches
    the ledger. It does not run for a refutation, for a refused verdict, or
    for the replay of a verdict that is already stored. When it refuses, the
    request stays pending and the Goal stays in [Verifying]. *)
val commit_verifier_decision
  :  ?before_proof_commit:proof_step
  -> tool_name:string
  -> start_time:Tool_timing.started
  -> Workspace_utils_backend_setup.config
  -> goal_id:string
  -> verification_run_id:string
  -> request_id:string
  -> criterion:Goal_store.criterion
  -> decision:verifier_decision
  -> evidence:string
  -> Tool_result.result

val reconcile_committed_proof :
  Workspace_utils_backend_setup.config ->
  goal_id:string ->
  (proof_reconciliation, Goal_store.write_error) result
(** Converges the Goal phase after a crash between the durable proof verdict
    write and the phase/event write. The existing verdict is reused without a
    model call or ledger rewrite. *)

val recover_current_proof : Workspace_utils_backend_setup.config -> goal_id:string ->
  (bool, Goal_store.write_error) result
(** Retain a matching pending request only while the Goal remains Verifying.
    A current committed verdict observed under that same Goal lock is reconciled
    instead of being replaced. Missing, idle, mismatched and confirmed records
    are refused: they do not prove that an earlier review ended. [Ok false]
    means the phase changed or its verdict was reconciled. *)

val confirm_completion : ?after_confirmation:confirmation_step ->
  Workspace_utils_backend_setup.config -> goal_id:string ->
  operator_id:string -> request_id:string -> verification_run_id:string ->
  criterion_revision:string -> (Goal_store.goal, Goal_store.write_error) result
(** Answers the Goal after the confirmation.

    HTTP-only operator authority. Identity comes from token-bound CanAdmin,
    never the request body or agent tool surface. Exact current proof
    required; a binding that does not name it is [Rejected], and a store
    this build cannot read is [Store_unavailable] with its own value.

    [after_confirmation] runs after the confirmation reached the verification
    ledger and before the phase is written. It also runs when the confirmation
    is repeated for a Goal that is already [Completed], so it must give the
    same answer the second time. When it refuses, the confirmation stays
    recorded, the phase does not move, and confirming again runs it again.

    The completed phase and its audit intent commit in one Goal write, and the
    outbox is drained before this returns. When the audit ledger refuses the
    append, the confirmation is still [Ok] and the intent stays in the outbox:
    the maintenance pass, a later Goal transition or this call repeated
    delivers it once. *)
