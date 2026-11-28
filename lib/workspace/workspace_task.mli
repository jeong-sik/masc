(** Workspace_task -- Task lifecycle: add, claim, transition, complete, cancel.

    This module is [include]d by {!Workspace}; all bindings are part of
    the public Workspace interface.  Re-exports {!Workspace_utils} and
    {!Workspace_state}.

    The implementation is split across three sub-modules that are
    re-exported via [include]:
    - {!Workspace_task_classify} — state classification, task actor kind,
      working agents, event helpers
    - {!Workspace_task_create} — dedup logic, add_task, batch_add_tasks
    - {!Workspace_task_claim} — claim_task_r and claim helpers *)

open! Workspace_utils

(** {1 Sub-module re-exports} *)

include module type of Workspace_task_classify
include module type of Workspace_task_create
include module type of Workspace_task_claim

type task_delete_outcome =
  | Task_deleted
  | Task_already_absent
  | Task_delete_cleanup_failed of string list

val delete_task_r : config -> task_id:string -> task_delete_outcome Masc_domain.masc_result
(** Delete one Task under the canonical backlog lock and clear any agent
    [current_task] cache that still points at it after the backlog commit.
    The backlog lock is held through Goal-link cleanup. An already-absent Task
    retries copy/link/cache settlement without incrementing the backlog revision.
    [Error (Masc_domain.Task (Masc_domain.Task_error.InvalidId _))] is
    returned before acquiring the backlog lock or writing any receipt when
    [task_id] fails {!Validation.Task_id.validate}. Other [Error] results mean
    no deletion committed in this call. [Task_delete_cleanup_failed]
    means the Task is absent but listed settlement obligations remain retryable.
    This is not a cross-file crash-atomic transaction. *)

type deletion_observation =
  { receipts : Masc_domain.task_deletion_receipt list
  ; copies : Workspace_backlog.copy_consistency
  }

type deletion_retry_error =
  | Unknown_deletion of string
  | Task_identity_reused of string
  | Deletion_storage_error of Masc_domain.masc_error

(** One primary snapshot and one copy-consistency observation, shared by every
    retained receipt. Cleanup_verified alone does not prove copy settlement. *)
val deletion_receipts_r : config -> (deletion_observation, string) result

(** Retry an exact durable deletion identity without deleting a live Task. *)
val retry_task_deletion_r : config -> deletion_id:string ->
  (task_delete_outcome, deletion_retry_error) result

(** {1 Task transitions} *)

(** Typed transition result. [noop = true] marks the idempotent case
    (e.g. release on an already-Todo task): status unchanged, no
    write/events. Callers must branch on this
    field, not on the message string. *)
type transition_outcome = Workspace_task_transitions.transition_outcome =
  { message : string
  ; noop : bool
  }

val transition_task_outcome_r :
  config -> agent_name:string -> task_id:string -> action:Masc_domain.task_action ->
  ?prepare_verification_request:
    (task:Masc_domain.task ->
     assignee:string ->
     verification_id:string ->
     claim:Masc_domain.verification_claim ->
     (unit, string) result) ->
  ?expected_version:int -> ?notes:string -> ?reason:string ->
  ?handoff_context:Masc_domain.task_handoff_context ->
  unit -> transition_outcome Masc_domain.masc_result

(** Cancel a Task under an authenticated operator's authority. The HTTP caller
    must require a token-bound CanAdmin identity and validate its workspace.
    Commits through the normal backlog transaction, preserving evidence and
    recording the operator separately from the former owner's cache cleanup.
    Already-Cancelled is a no-op; Done and blank reasons are refused. *)
val cancel_task_as_operator_r :
  config -> operator_id:string -> task_id:string -> reason:string ->
  ?expected_version:int -> unit -> transition_outcome Masc_domain.masc_result

(** Commit a completion verdict issued by a [Masc_domain.completion_authority].

    Separate from {!transition_task_outcome_r} because a verdict is not an agent
    action. The caller must authenticate or otherwise validate the authority
    before constructing its provenance value. This is the only path that
    resolves an [AwaitingVerification] obligation.

    [evaluator_runtime] names the configured runtime that produced the verdict,
    and lands in every structured projection alongside the authority identity.
    The authority actor is a fresh id per review and so groups nothing; the
    runtime key is what a verdict history can be aggregated on. Omit it for a
    human operator verdict, where no evaluator ran.

    [evidence_reads] is what the evaluator read before it reported, as an
    object the caller projects from the review's execution. It lands on the
    verdict activity event and the verdict audit row, and on no subscription
    push. Omit it for a human operator verdict, where no evaluator read. *)
val commit_verdict_r :
  config ->
  authority:Masc_domain.completion_authority ->
  verdict:Masc_domain.completion_verdict ->
  task_id:string ->
  verification_id:string ->
  ?notes:string ->
  ?evaluator_runtime:string ->
  ?evidence_reads:Yojson.Safe.t ->
  unit ->
  transition_outcome Masc_domain.masc_result

val transition_task_r :
  config -> agent_name:string -> task_id:string -> action:Masc_domain.task_action ->
  ?prepare_verification_request:
    (task:Masc_domain.task ->
     assignee:string ->
     verification_id:string ->
     claim:Masc_domain.verification_claim ->
     (unit, string) result) ->
  ?expected_version:int -> ?notes:string -> ?reason:string ->
  ?handoff_context:Masc_domain.task_handoff_context ->
  unit -> string Masc_domain.masc_result

val release_task_r :
  config -> agent_name:string -> task_id:string ->
  ?expected_version:int ->
  ?handoff_context:Masc_domain.task_handoff_context -> unit -> string Masc_domain.masc_result

type shutdown_task_release_plan = Workspace_task_transitions.shutdown_task_release_plan =
  | Release_with_handoff of Masc_domain.task_handoff_context
  | Already_receipted of string

type shutdown_task_release = Workspace_task_transitions.shutdown_task_release =
  | Shutdown_released
  | Shutdown_receipted

type shutdown_task_release_outcome = Workspace_task_transitions.shutdown_task_release_outcome =
  { task_id : string
  ; backlog_version : int
  ; release : shutdown_task_release
  ; post_commit_error : Masc_domain.masc_error option
  }

val release_task_for_shutdown_r :
  config -> agent_name:string -> task_id:string ->
  plan:(Masc_domain.backlog -> Masc_domain.task -> shutdown_task_release_plan Masc_domain.masc_result) ->
  unit -> shutdown_task_release_outcome Masc_domain.masc_result
(** Acquire the canonical backlog lock once, read its latest source, run the
    pure shutdown planner, and release through the ordinary Task FSM/writer
    before that acquisition ends. The planner must check the original shutdown
    scope and exact operation receipt; it may return only a handoff or the ID
    of an already-receipted original Todo (possibly before the requested Task).
    The receipt branch skips the FSM, writes and events, returning that exact
    ID for the caller to record before releasing any other Task. The planner
    must not perform I/O, call owners or acquire locks.

    [backlog_version] is the exact observed/committed canonical revision, not a
    subsequent read. [Shutdown_receipted] is the checked receipt/no-write case.
    [post_commit_error] preserves a returned Task post-write projection failure;
    backlog mirror/recovery warnings retain the existing writer observations.
    [Error] may also follow a primary commit: it is not proof of no effect.
    Observe the canonical exact-operation receipt before any further action;
    never blindly replay. Ordinary {!release_task_r} keeps its caller-supplied
    global revision CAS contract. *)

(** {1 Explicit operator recovery} *)

type operator_task_recovery_result =
  { task_id : string
  ; previous_status : Masc_domain.task_status
  ; previous_assignee : string
  ; backlog_version : int
  ; post_commit_errors : string list
  }

val recover_owned_task_to_todo_r :
  config ->
  operator_actor:string ->
  task_id:string ->
  expected_assignee:string ->
  expected_version:int ->
  reason:string ->
  unit ->
  operator_task_recovery_result Masc_domain.masc_result
(** Explicit compare-and-set recovery for a task whose owner cannot continue.
    Only [Claimed] and [InProgress] tasks are eligible. The persisted assignee
    and backlog version must exactly match the operator's observation.

    This function performs no liveness, elapsed-time, name-shape, or status-file
    inference. Authorization belongs to the operator tool boundary. *)

(** {1 Release after a rejection nobody can receive} *)

type unroutable_rejection_release =
  | Released of
      { previous_status : Masc_domain.task_status
      ; backlog_version : int
      ; post_commit_errors : string list
      }
  | Producer_became_routable
      (** A Keeper queue appeared at the producer's name between the routing
          decision and the lock this release takes. The verdict can be
          delivered after all, so the task is left where the delivery expects
          to find it and the obligation is kept. *)
  | Producer_route_unread of { detail : string }
      (** [still_unroutable] answered [Error]: the producer's route could not
          be read inside the lock, for example a file at its Keeper meta path
          that this binary does not decode. That may still be a Keeper, so the
          task is left untouched and the obligation is kept. [detail] is the
          read's own error. *)
  | Rejection_superseded
      (** The exact pending rejection no longer stands. A newer rejection
          for the same producer is not authority to release this one. *)

val release_unroutable_rejected_task_r :
  config ->
  authority:Masc_domain.completion_authority ->
  task_id:string ->
  producer:string ->
  verification_id:string ->
  reason:string ->
  still_unroutable:(unit -> (bool, string) result) ->
  unit ->
  unroutable_rejection_release Masc_domain.masc_result
(** Return a rejected task to [Todo] when the rejection has no producer Keeper
    to be delivered to. The producer named on the task is an agent whose
    session is gone, so the ordinary [Release] — which only its own assignee
    may call — can never run, and the task would sit in [InProgress] for good.

    Released only from [InProgress] still held by [producer], and
    only while [still_unroutable] — asked inside the lock that decides, so a
    Keeper queue appearing after the routing decision is seen rather than
    raced past — answers [true]. A current relation with a missing or
    conflicting Task is an error and leaves the backlog untouched.

    The exact pending task/verification/producer/reason/authority relation is
    checked under the deciding lock. Release retires pending and delivered
    relations in the same lease-fenced Task commit. A later submission or
    rejection by the same producer is never released using the old identity.

    The released-by actor is read from [authority], never supplied by the
    caller: recording the vanished assignee would leave the ledger claiming
    that agent released its own task.

    The verdict's [reason] and [verification_id] are written onto the task's
    handoff context, so whoever claims it next reads why it came back. *)

(** {1 Task cancellation} *)


val link_task_execution_artifacts_r :
  config -> task_id:string ->
  ?session_id:string -> ?operation_id:string ->
  unit -> string Masc_domain.masc_result

(** {1 Re-exported scheduling result} *)

type claim_next_result = Masc_domain.claim_next_result =
  | Claim_next_claimed of {
      task_id : string;
      title : string;
      priority : int;
      message : string;
    }
  | Claim_next_no_unclaimed
  | Claim_next_error of string
