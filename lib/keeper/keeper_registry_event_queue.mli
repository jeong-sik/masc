(** Per-keeper event-queue access.

    SSOT for enqueueing / draining the per-keeper stimulus queue.
    The durable state ({!Keeper_event_queue_schema.state}) is authoritative.  Mutations commit that one
    durable state first, then publish its pending projection into the
    entry-owned [event_queue : Keeper_event_queue.t Atomic.t].  No central
    registry Atomic is touched. *)

type accepted_cancellation = Keeper_event_queue_persistence.accepted_cancellation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }

type accepted_transfer = Keeper_event_queue_persistence.accepted_transfer =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  }

type source_terminal_receipt = Keeper_event_queue_persistence.source_terminal_receipt =
  | Hitl_terminal of Keeper_event_queue.hitl_resolution
  | Turn_completed

type accepted_source_terminal = Keeper_event_queue_persistence.accepted_source_terminal =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; source_receipt : source_terminal_receipt
  }

type transition = Keeper_event_queue_persistence.transition =
  | Cancel_accepted of accepted_cancellation
  | Transfer_accepted of accepted_transfer
  | Ack_source_terminal of accepted_source_terminal

type transition_receipt = Keeper_event_queue_persistence.transition_receipt
type outbox_entry = Keeper_event_queue_persistence.outbox_entry

type transition_result = Keeper_event_queue_persistence.transition_result =
  | Transition_applied of transition_receipt
  | Transition_already_applied of transition_receipt
  | Transition_committed_followup_failed of
      { receipt : transition_receipt
      ; stage : Keeper_event_queue_persistence.followup_stage
      ; detail : string
      }

type transfer_pending_error =
  | Transfer_pending_storage_error of string
  | Transfer_pending_shutdown_reserved of Keeper_shutdown_types.Operation_id.t

val transfer_pending_error_to_string : transfer_pending_error -> string

type source_ack_result =
  | Acked of transition_receipt
  | Already_acked of transition_receipt
  | Ack_committed_followup_failed of
      { receipt : transition_receipt
      ; stage : Keeper_event_queue_persistence.followup_stage
      ; detail : string
      }

(** How one admitted turn's terminal settled its entry. [Turn_selection_withdrawn]
    means another transition (a schedule withdrawal, a transfer, another
    terminal receipt) took the entry out of the pending queue while the turn
    ran, so nothing was written and nothing is left to settle. *)
type turn_ack_result =
  | Turn_source_acked of source_ack_result
  | Turn_selection_withdrawn


val peek_when_result :
  base_path:string ->
  string ->
  now:float ->
  ready:(Keeper_event_queue.stimulus -> bool) ->
  (Keeper_event_queue.stimulus option, string) result

val pending_selections_result :
  base_path:string ->
  string ->
  (Keeper_event_queue_state.pending_selection list, string) result
(** Read every exact pending selection in durable queue order without
    consuming it. *)

val intake_selections_result :
  base_path:string ->
  string ->
  (Keeper_event_queue_state.pending_selection list, string) result
(** Read deliverable pending entries under strict [Immediate] priority and
    deterministic [Normal]/[Low] alternation. Schedules whose history
    cannot authorize delivery remain available to {!pending_selections_result}. *)

val admitted_selection_standing_result :
  base_path:string ->
  string ->
  selection:Keeper_event_queue_state.pending_selection ->
  (Keeper_event_queue_state.admitted_selection_standing, string) result
(** Dispatch-time view of one admitted selection
    ({!Keeper_event_queue_state.admitted_selection_standing}): still pending,
    or withdrawn after intake by another transition. *)

val ack_pending_result :
  base_path:string ->
  string ->
  selection:Keeper_event_queue_state.pending_selection ->
  (unit, string) result

val ack_all_pending_result :
  base_path:string ->
  string ->
  selections:Keeper_event_queue_state.pending_selection list ->
  (unit, string) result
(** {!Keeper_event_queue_persistence.ack_all_pending_result}, publishing the
    commit like {!ack_pending_result}. *)

val ack_pending_unless_result :
  base_path:string ->
  string ->
  selection:Keeper_event_queue_state.pending_selection ->
  withhold:(unit -> ('kept option, string) result) ->
  ('kept Keeper_event_queue_persistence.guarded_ack, string) result
(** {!Keeper_event_queue_persistence.ack_pending_unless_result}, publishing a
    committed ACK like {!ack_pending_result}. *)

val cancel_pending_accepted_result :
  base_path:string ->
  string ->
  applied_at:float ->
  cancellation:accepted_cancellation ->
  (transition_result, string) result
(** Commit an exact pending accepted cancellation and publish the post-commit
    pending projection when the owner currently has a live registry lane. *)

val cancel_scheduled_wakes_result :
  ?except:string ->
  base_path:string ->
  string ->
  applied_at:float ->
  schedule_ids:string list ->
  reason:string ->
  (int, string) result
(** Cancel every pending row that a schedule in the given set left, the
    scheduler's [Schedule_due] row and the row of a cable alike
    ({!Keeper_schedule_row.left_by}), through the exact accepted-cancellation
    transition. The rows of the occurrence [except] stay. Each
    receipt is projected to the reaction ledger right after its commit, so the
    outbox is empty when the call returns: the next entry of the same call and
    the keeper's next turn ack are not refused. Returns the number of pending
    entries removed. This is the cancel-propagation half of task-370: a
    cancelled schedule's enqueued utterances leave the durable queue at the
    cancel boundary instead of riding the wake path. An entry a running turn
    was given is cancelled too, and that turn's terminal answers
    [Turn_selection_withdrawn]. *)

val withdraw_scheduled_rows_result :
  of_schedule:(Keeper_event_queue.stimulus -> bool) ->
  base_path:string ->
  string ->
  applied_at:float ->
  reason:string ->
  (int, string) result
(** {!cancel_scheduled_wakes_result} for a caller that has read already which
    rows its schedules left ({!Keeper_schedule_row.left_by}) and withdraws
    them from several Keepers. *)

val transfer_pending_accepted_result :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string ->
  string ->
  applied_at:float ->
  transfer:accepted_transfer ->
  (transition_result, transfer_pending_error) result
(** Commit an exact pending accepted transfer transition and publish the
    post-commit source pending projection when the owner is registered. The
    source mutation owns the same durable-intake authority as schedule retry
    repair, so the resolved owner cannot change between retry validation and
    its acceptance commit. A live [intake_token] lets a transaction preserve
    a wider source-and-target intake fence without reacquiring this mutex. *)

val ack_pending_source_terminal_result :
  base_path:string ->
  string ->
  acked_at:float ->
  source_terminal:accepted_source_terminal ->
  (source_ack_result, string) result
(** Commit one exact terminal source ACK, publish the post-commit pending
    projection when the owner is registered, and project its durable reaction
    evidence before another source can settle. *)

val terminalize_pending_turn_completed_result :
  base_path:string ->
  string ->
  applied_at:float ->
  selection:Keeper_event_queue_state.pending_selection ->
  (turn_ack_result, string) result
(** Commit a source-bearing completion receipt for one successful admitted
    turn, publish the post-commit pending projection, and project its durable
    reaction evidence before another source can settle. An entry already
    withdrawn answers [Turn_selection_withdrawn]. *)

(** Enqueue a stimulus on the keeper's event queue. An owner not registered yet
    may receive durable work so a later lane can replay it. A surrounding
    durable-intake fence supplies [intake_token]; otherwise this function
    acquires the Keeper fence itself. *)
val enqueue :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string -> string -> Keeper_event_queue.stimulus -> unit

val enqueue_for_entry :
  Keeper_registry.registry_entry -> Keeper_event_queue.stimulus -> unit
(** Use the selected Keeper's resolved owner for the fence, durable queue
    and pending cell. The queue remains authoritative through lane replacement. *)

val enqueue_durable_result :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token
  -> base_path:string
  -> string
  -> Keeper_event_queue.stimulus
  -> (unit, string) result
(** Commit an external decision and publish the committed pending order to
    the live Keeper. An identical [post_id] and decision are idempotent.
    A different typed payload for the same [post_id] is a conflict.
    A failed commit must not acknowledge delivery. *)

type enqueue_if_missing_durable_result =
  | Enqueued
  | Already_present
  | Already_retired
  | Receipt_unavailable of string
  | Identity_conflict of string
  | Storage_error of string

type verdict_publication =
  | Pending_verdict of (unit -> unit)
  | Settled_verdict

val enqueue_verdict_deferred_notifications_result :
  intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string -> string -> Keeper_event_queue.stimulus ->
  (verdict_publication, string) result
(** Confirm the exact Task verdict under the queue owner lock with a live
    intake token acquired before the backlog lock. Publish the pending
    projection after a strict snapshot write. Run inventory and working
    context notifications and the wake outside the enclosing fences.
    A settled verdict needs none of these follow-ups. *)

val enqueue_if_missing_durable_result :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token
  -> base_path:string
  -> event_id:string
  -> string
  -> Keeper_event_queue.stimulus
  -> enqueue_if_missing_durable_result
(** Durably enqueue a judged Board-attention event by its opaque producer
    identity. [event_id] must byte-equal the [candidate_id] carried by the
    typed [Board_attention] payload. No post id, content, or other derived
    field participates in identity. [Already_retired] means the exact
    admission has left this queue. Finish the producer write without
    requesting another wake. *)

type enqueue_stimulus_durable_result =
  | Stimulus_enqueued
  | Stimulus_already_present
  | Stimulus_shutdown_reserved of Keeper_shutdown_types.Operation_id.t
      (** This shutdown operation holds the Keeper's intake, so the queue was
          neither read nor written and its store is not at fault. The refusal
          stands for as long as the operation holds the intake; no amount of
          time clears it. The producer keeps its source. *)
  | Stimulus_storage_error of string

val shutdown_reserved_detail : Keeper_shutdown_types.Operation_id.t -> string
(** The words of a {!Stimulus_shutdown_reserved} refusal, for a caller that
    reports it as text. *)

type transfer_target_error =
  | Transfer_target_name_mismatch of
      { expected : string
      ; actual : string
      }
  | Transfer_target_metadata_read_failed of string
  | Transfer_target_metadata_absent
  | Transfer_target_trace_changed

val transfer_target_error_to_string : transfer_target_error -> string

type transfer_projection_result =
  | Transfer_projection_committed
  | Transfer_projection_already_committed
  | Transfer_projection_storage_error of string
  | Transfer_projection_target_unavailable of transfer_target_error
  | Transfer_projection_shutdown_reserved of Keeper_shutdown_types.Operation_id.t

val confirm_pending_stimulus_result :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string -> string -> source_incarnation:int64 ->
  Keeper_event_queue.stimulus -> (unit, string) result
(** Reconfirm and publish an exact pending occurrence for the resolved
    owner under its intake fence. A withdrawn or replaced source returns
    an error without re-enqueueing. *)

val enqueue_stimulus_durable_result :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token
  -> base_path:string
  -> string
  -> Keeper_event_queue.stimulus
  -> enqueue_stimulus_durable_result
(** Durably enqueue an already-typed deterministic stimulus only when its
    {!Keeper_event_queue.admission_identity_equal} identity is absent from
    pending and the transition outbox. This explicit-result
    path is for structurally addressed signals whose delivery must commit
    before a wake hint. Board-attention judgments use the stricter
    opaque-event-id API above. *)

type 'a stimulus_admission_result =
  | Admission_completed of 'a
  | Admission_shutdown_reserved of Keeper_shutdown_types.Operation_id.t
      (** A shutdown operation holds the Keeper's intake: [f] did not run and
          nothing was written. *)
  | Admission_storage_error of string
      (** The owner did not resolve, or the lock or [f] raised. A stimulus [f]
          admitted before a raise stays committed. *)

val enqueue_tool_results :
  intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string -> string -> Keeper_event_queue.tool_result_ready list ->
  (Keeper_event_queue_state.result_wakes, string) result
(** Commit and publish one discovered batch in the caller's intake. The
    caller read the batch in that same intake, so a purge cannot fall between
    the two. No input can be a scheduled occurrence or a fork result. *)

val with_stimulus_admission :
  base_path:string ->
  string ->
  ((Keeper_event_queue.stimulus ->
    (Keeper_event_queue_persistence.enqueue_stimulus_result, string) result) -> 'a) ->
  'a stimulus_admission_result
(** {!Keeper_event_queue_persistence.with_stimulus_admission} inside the
    Keeper's durable intake fence. Lock order is intake fence, then owner lock,
    the same as {!enqueue_stimulus_once_durable_result}. A committed admission
    publishes the pending queue before [admit] returns. *)

type 'a delivery = Ordinary of enqueue_stimulus_durable_result | Claimed of 'a

val prior_delivery_result :
  not_before:float -> base_path:string -> string -> Keeper_event_queue.stimulus ->
  (bool, string) result
(** Read durable queue, fork and ledger evidence for group delivery.
    This observation does not reserve a recipient. Intake rechecks it. *)

val enqueue_or_claim_once_durable_result :
  not_before:float -> base_path:string -> string ->
  claim:(unit -> ('a option, string) result) -> Keeper_event_queue.stimulus -> 'a delivery
(** Same deduplication and shutdown fence as ordinary admission. [claim]
    is a blocking durable commit for a proven absent source under the queue
    lock. The claimant must also recognize its prior commits on retries. *)

val enqueue_stimulus_once_durable_result :
  ?not_before:float ->
  base_path:string -> string -> Keeper_event_queue.stimulus -> enqueue_stimulus_durable_result
(** One-shot producer delivery with the same pending/outbox deduplication,
    plus same-source payload conflict rejection and strict snapshot durability,
    including exact replays. Exact source reaction evidence is checked under
    the owner lock; incomplete negative evidence rejects the delivery. A
    source that already entered a turn or reached a durable queue terminal is
    not recreated, including after consumption and producer-ack failure.

    [not_before] is the request's submission time as a Unix timestamp; it
    narrows the negative-evidence scan to day partitions at or after that UTC
    day, so a torn write from an unrelated older partition does not reject a
    new delivery. Callers that know the submission time (the durable producer
    path does) should always pass it; omitting it scans the whole ledger. *)

val check_fresh_transfer_result :
  intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string -> transfer:accepted_transfer -> (unit, string) result
(** Check a proposed transfer before removing the source. The caller holds
    both intake fences. This check does not replace validation at install. *)

val confirm_bound_transfer_result :
  intake_token:Keeper_shutdown_intake_fence.intake_token ->
  base_path:string -> transfer:accepted_transfer -> (unit, string) result
(** Confirm a binding found at the destination without authorizing a first
    delivery from a compact source witness alone. *)

val project_accepted_transfer_durable_result :
  ?intake_token:Keeper_shutdown_intake_fence.intake_token
  -> base_path:string
  -> string
  -> transfer:accepted_transfer
  -> transfer_projection_result
(** Strict target transfer projection. The exact source and operation identity
    are durably accounted in the target queue state before the pending
    projection becomes visible. Accounting survives consumption, and an exact
    durable replay converges even after the target identity rotates. A first
    target effect is authorized against the recorded generation/trace; a target
    shutdown reservation or identity mismatch rejects the
    projection before any durable mutation. A live [intake_token] lets the
    caller hold that target fence before committing a corresponding source
    ACK. *)

type hitl_resolution_enqueue_error =
  | Hitl_recipient_absent
      (** No Keeper exists with the addressed name, so the resolution wake
          can never be consumed. Callers settle the durable delivery instead
          of replaying a permanent failure at every boot. *)
  | Hitl_enqueue_failed of string

val hitl_resolution_enqueue_error_to_string :
  hitl_resolution_enqueue_error -> string

val enqueue_hitl_resolution_durable_result :
  base_path:string
  -> keeper_name:string
  -> approval_id:string
  -> decision:Keeper_event_queue.hitl_resolution_decision
  -> channel:Keeper_continuation_channel.t
  -> (unit, hitl_resolution_enqueue_error) result
(** Build and durably enqueue the canonical [Hitl_resolved] stimulus. This is
    the single construction boundary shared by the server composition root and
    nonblocking-approval tests; callers may signal a live fiber only after this
    function returns [Ok ()]. An absent recipient is reported as
    [Hitl_recipient_absent] so callers can settle the obligation instead of
    treating it as a transient delivery failure. *)

(** Read-only snapshot of the keeper's queue. If the keeper is not registered,
    read the durable snapshot so diagnostics still expose pending replay.
    Durable read failures remain explicit. *)
val snapshot_result :
  base_path:string -> string -> (Keeper_event_queue.t, string) result

val durable_state_result :
  base_path:string -> string -> (Keeper_event_queue_state.t, string) result
(** Read the authoritative durable queue state, including pending entries,
    transition outbox, and projected typed dispositions. Unlike
    {!snapshot_result}, this never returns a process-local Atomic projection.
    Absence of both the current snapshot and transition WAL is the valid empty
    state used before the first durable enqueue. *)

val reprioritize_pending_result :
  base_path:string ->
  string ->
  selection:Keeper_event_queue_state.pending_selection ->
  urgency:Keeper_event_queue.urgency ->
  (int64, string) result

val retain_checkpoint_batch_report :
  base_path:string -> string ->
  selections:Keeper_event_queue_state.pending_selection list ->
  (Keeper_event_queue_persistence.checkpoint_retention, string) result
(** Retain and publish the checkpoint once. Return the withdrawals observed
    by that same locked transaction along with any per-entry failures. *)

val retain_checkpoint_batch_result :
  base_path:string -> string ->
  selections:Keeper_event_queue_state.pending_selection list ->
  ((Keeper_event_queue_state.pending_selection * string) list, string) result
(** Retain the exact checkpoint batch and rotate it in one snapshot
    transaction. Connector conversations move with their unadmitted pending
    suffix in FIFO order. Withdrawn selections are skipped under the owner
    lock without restoring their sources. Publish only after durable
    confirmation; changed selections remain explicit failures while
    independent valid work still progresses. *)

