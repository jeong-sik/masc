(** Verification_protocol -- immutable verification submission plus
    notifications for committed Task FSM transitions. The request stores only
    submit-time evidence; Task status owns the pending obligation and outcome. *)

(** {1 Submit phase} *)

val prepare_submit_request :
  config:Workspace.config ->
  task_id:string ->
  assignee:string ->
  verification_id:string ->
  claim:Masc_domain.verification_claim ->
  (Workspace_hooks.verification_request_writer, string) result
(** [prepare_submit_request ~config ~task_id ~assignee ~verification_id ~claim]
    reads the submitted evidence and answers with the writer of the request
    record that the completion authority reads. It holds no backlog lock: one
    file after another is read from the producer's machine. [claim] contains
    the current producer evidence; the protocol does not merge another handoff
    into it. Returns [Error _] when an [artifact:] reference is
    submitted without a trustworthy producer tree. A declared endpoint
    needs a current snapshot belonging to the assignee. Host reads bind
    one root before capture. Notes need no artifact reader.

    The Task FSM caller gives the writer the already-transitioned snapshot
    whose status and handoff it will commit. The writer returns [Error _] when
    persistence fails.

    A [check:] reference is captured with masc's own comparison of the
    submitted files with the ones that run saw: the same, the same with files
    the run did not see, different, or not compared
    ({!Verification_check_evidence}). One whose run the record does not hold
    with its end also returns [Error _], and so does one whose end may be in a
    row of the record that did not read; what the run said never does. *)

val delete_verification_request :
  config:Workspace.config ->
  verification_id:string ->
  (unit, string) result
(** Compensation: remove the verification record for
    [verification_id] when its task_status commit did not land, so the two
    stores never disagree, and the files stored for it. A missing record is
    success (idempotent). *)

val notify_submit_for_verification :
  config:Workspace.config ->
  task:Masc_domain.task ->
  assignee:string ->
  verification_id:string ->
  claim:Masc_domain.verification_claim ->
  unit
(** [notify_submit_for_verification ...] emits the
    [masc/verification/requested] SSE event without mutating state.
    Used by callers that have already written the request record
    ({!prepare_submit_request}) but need a separate SSE broadcast. *)

(** {1 Task verdict notifications} *)

val notify_approve_verification :
  task_id:string ->
  authority:Masc_domain.completion_authority ->
  verification_id:string ->
  notes:string ->
  unit
(** [notify_approve_verification ...] emits the SSE
    [masc/verification/verdict] event with [verdict=approved]. The [type]
    field carries the event name, and [authority_kind]/[authority_actor]
    carry typed provenance.
    State-free — no FSM mutation, no journal write. *)

val notify_reject_verification :
  task_id:string ->
  authority:Masc_domain.completion_authority ->
  verification_id:string ->
  reason:string ->
  unit
(** [notify_reject_verification ...] emits the SSE
    [masc/verification/rejected] event with [verdict=rejected]. The [type]
    field carries the event name, and [authority_kind]/[authority_actor]
    carry typed provenance.
    State-free. *)

(** How soon an armed retry fires. [Full_interval] is a timer this stall
    armed itself: it fires after [seconds]. [Shared_timer] is a timer that
    was already running when this stall joined its batch. *)
type retry_delay =
  | Full_interval of { seconds : float }
  | Shared_timer

(** What the completion authority did with a review that committed no
    verdict, reported by the scheduling owner after it acted.
    [Retry_scheduled] means a retry of this verification is armed;
    [No_retry_armed] means this attempt armed nothing, so the next look
    comes from the producer resubmitting, an operator verdict, or the
    authority's whole-backlog sweep. *)
type stall_disposition =
  | Retry_scheduled of { delay : retry_delay }
  | Original_observation_scheduled of { delay : retry_delay }
  | Original_repair_required
  | No_retry_armed

module For_testing : sig
  val verdict_event_json :
    authority:Masc_domain.completion_authority ->
    task_id:string ->
    verification_id:string ->
    verdict:Masc_domain.completion_verdict ->
    notes:string ->
    timestamp:float ->
    Yojson.Safe.t
end
