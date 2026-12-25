(** Pure durable state machine for one Keeper event queue owner.

    The current snapshot and full-pre-state transition WAL jointly form the
    durable authority. This module performs no I/O; persistence supplies the
    atomic file boundary and publishes [pending] into the live registry only
    after a durable commit. *)

type accepted_cancellation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }
(** Exact operator authority for terminally cancelling one accepted event.
    [source_incarnation] fences the observed paused owner;
    [operator_operation_id] makes replay/conflict explicit. *)

type accepted_transfer =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  }
(** Exact causal authority for terminally transferring one accepted event.
    [target_trace_id] prevents delayed outbox replay
    from projecting into a purged or same-name replacement Keeper. *)

type source_terminal_receipt =
  | Hitl_terminal of Keeper_event_queue.hitl_resolution
  | Turn_completed
(** Closed terminal source evidence. HITL completion is intrinsically
    represented by its durable event payload. [Turn_completed] records a
    successful admitted turn; the exact source remains in the transition
    receipt instead of being discarded by a raw ACK. *)

type accepted_source_terminal =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; source_receipt : source_terminal_receipt
  }

type transition =
  | Cancel_accepted of accepted_cancellation
  | Transfer_accepted of accepted_transfer
  | Ack_source_terminal of accepted_source_terminal

val transition_source : transition -> Keeper_event_queue.stimulus
val transition_source_incarnation : transition -> int64

type transition_receipt =
  { transition_id : string
  ; event_id : string
  ; applied_at : float
  ; transition : transition
  }

type projected_disposition_kind =
  | Projected_cancel of { reason_ref : string }
  | Projected_transfer of
      { from_keeper : string
      ; to_keeper : string
      ; target_trace_id : Keeper_id.Trace_id.t
      }
  | Projected_hitl_terminal
  | Projected_turn_completed

type projected_source_kind =
  | Source_board_signal
  | Source_board_attention
  | Source_bootstrap
  | Source_schedule_due
  | Source_connector_attention
  | Source_hitl_resolved
  | Source_ask_answered
  | Source_completion_authority_rejected
  | Source_task_outcome
  | Source_task_cancelled
  | Source_workspace_message
  | Source_delegate_completed
  | Source_composition_completed
  | Source_fork_completed
  | Source_check_run_finished
  | Source_tool_result_ready
  | Source_patchbay_event

type projected_disposition_witness =
  { transition_id : string
  ; event_id : string
  ; applied_at : float
  ; operator_operation_id : string
  ; transition_ref : string
  ; source_ref : string
  ; post_id : string
  ; urgency : Keeper_event_queue.urgency
  ; source_arrived_at : float
  ; source_kind : projected_source_kind
  ; source_incarnation : int64
  ; kind : projected_disposition_kind
  }

type durable_disposition =
  | Current_receipt of transition_receipt
  | Projected_witness of projected_disposition_witness

val durable_of_projected_receipt : transition_receipt -> durable_disposition
type outbox_entry =
  { receipt : transition_receipt
  ; stimuli : Keeper_event_queue.stimulus list
  }

type pending_selection =
  { source : Keeper_event_queue.stimulus
  ; admitted_revision : int64
  ; arrival : int64
  ; checkpoint_retentions : int
  ; first_admitted_at : float option
  }
(** One exact durable queue entry. [admitted_revision] is the current
    exact-selection fence; deferral and reprioritization advance it. Exact
    selection combines it with {!source_snapshot_ref}.

    [arrival] numbers the entry when the queue first admits it. The number is
    unique among the entries of one queue and never changes afterwards:
    retention, deferral and reprioritization preserve it, while an ACK followed
    by reinsertion creates a new entry with a later number. It names the entry,
    not its content or its position, so it is not an exact selection fence; use
    [admitted_revision] for that. Read it through {!same_entry}.

    [first_admitted_at] is the observed epoch time of first durable queue
    admission. [None] means the admission boundary recorded no clock evidence;
    it must not be derived from the source timestamp or a later observation.
    Retention, deferral and reprioritization preserve it. It is diagnostic only. *)

type t =
  { revision : int64
  ; next_arrival : int64
  ; pending_entries : pending_selection list
  ; last_transition : transition_receipt option
  ; projected_dispositions : durable_disposition list
  ; evicted_transition_ids : string list
  ; transition_outbox : outbox_entry list
  ; accepted_transfer_projections : accepted_transfer list
  ; last_non_immediate_served : Keeper_event_queue.urgency option
  }

type transition_result =
  | Transition_applied of transition_receipt
  | Transition_already_applied of transition_receipt

type transfer_projection_result =
  | Transfer_projected
  | Transfer_already_projected

val empty : t
val max_pending_entries : int
val max_transition_outbox_entries : int
val revision : t -> int64
val pending : t -> Keeper_event_queue.t
val pending_selections : t -> pending_selection list
(** FIFO pending entries with their exact source incarnation authority. *)

val intake_ordered_selections : t -> pending_selection list
(** Pending entries ordered under strict [Immediate] priority and deterministic
    [Normal]/[Low] alternation from {!last_non_immediate_served}, preserving
    within-lane FIFO order. *)

val schedule_cancel_operation_id :
  keeper_name:string ->
  admitted_revision:int64 ->
  Keeper_event_queue.stimulus ->
  string
(** Deterministic operation ID for internal schedule-wake cancellations. *)

val schedule_can_leave : projected_source_kind -> bool
(** Whether an occurrence of a schedule can wait in a queue as a row of this
    kind: the scheduler's own row, or the row of a cable that carried its
    tick. *)

val is_schedule_cancel_cancellation :
  keeper_name:string -> accepted_cancellation -> bool
(** An internal withdrawal requires a source that {!schedule_can_leave} and
    the exact deterministic id for its Keeper, source and admission
    revision. *)

val last_non_immediate_served : t -> Keeper_event_queue.urgency option
(** Non-immediate urgency currently held in this state ([Normal] or [Low]),
    used by {!peek_when} for lane preference. On snapshot
    load it is derived from retained transition evidence, which may not
    include every acknowledgement. *)

val derived_last_non_immediate_served :
  transition_outbox:outbox_entry list ->
  last_transition:transition_receipt option ->
  projected_dispositions:durable_disposition list ->
  Keeper_event_queue.urgency option
(** Reconstruct the most recently served non-immediate urgency across legacy or
    partially projected snapshots in strict reverse-chronological precedence:
    1. [transition_outbox] (an applied transition awaiting projection),
    2. [last_transition] (the latest projected full receipt),
    3. [projected_dispositions] (newest-first displaced history). *)

val same_entry : pending_selection -> pending_selection -> bool
(** The two values describe the same queue entry, whatever edits happened
    between the reads. Content, urgency and [admitted_revision] are not
    compared; an ACK followed by reinsertion is a different entry. *)

val source_snapshot_ref : Keeper_event_queue.stimulus -> Agent_core_sha256.t
(** Stable SHA-256 reference derived from the exact typed source snapshot. It
    exposes no raw payload bytes; [source_incarnation] separately identifies a
    later reinsertion of the same snapshot. *)

val disposition_reason_ref : string -> string
(** Domain-separated digest for exact cancellation-reason replay matching. *)

val resolve_pending_selection :
  source_ref:Agent_core_sha256.t ->
  source_incarnation:int64 ->
  t ->
  (pending_selection, string) result
(** Resolve one exact pending source without consulting the global queue
    revision or queue position. *)

val last_transition : t -> transition_receipt option
val projected_dispositions : t -> durable_disposition list
(** Newest-first projected dispositions. The current receipt remains full;
    displaced history is a compact exact-replay witness. *)

val transition_receipt_is_projected : transition_receipt -> t -> bool
(** Exact full-receipt or compact-fingerprint membership used by WAL replay. *)

val evicted_transition_ids : t -> string list
(** Bounded newest-first witness of transition IDs evicted from
    [last_transition] with [retain_previous = false], so crash/lock-free WAL
    replay distinguishes genuinely retired transitions from divergent WAL rows. *)

val transition_id_is_evicted : string -> t -> bool

val prior_disposition_by_operation_id :
  string -> t -> durable_disposition option
(** Return the unique durable disposition for an operator operation ID from
    either the current outbox or projected history. *)

val transition_outbox : t -> outbox_entry list
val accepted_transfer_projections : t -> accepted_transfer list

val with_pending : Keeper_event_queue.t -> t -> t
val with_pending_at : admitted_at:float -> Keeper_event_queue.t -> t -> (t, string) result
(** Record the supplied finite admission clock only for newly inserted entries.
    Existing entries, including an unknown admission clock, retain their evidence. *)

type result_wakes =
  { wake_pending : bool
  ; deferred : bool
  }

val capacity_error : string

val admit_tool_results :
  arrived_at:float -> admitted_at:float -> Keeper_event_queue.tool_result_ready list ->
  t -> (t * result_wakes, string) result
(** Insert the first unseen results up to capacity. Keep earlier entries
    and transition-outbox deliveries intact. Duplicates reuse their original
    position and priority. [deferred] leaves the rest in the producer
    outbox. [wake_pending] means a requested input is runnable, even on
    a capacity-limited retry. A transition awaiting projection is not
    runnable. A duplicate-only batch returns the identical state object. *)

type admission_identity =
  | By_event
  | Unique_post_id

type admission =
  | Accounted_for
  | Admit of (admitted_at:float -> (t, string) result)

val plan_admission :
  admission_identity -> Keeper_event_queue.stimulus -> t -> (admission, string) result
(** Inspect pending entries and the transition outbox in this immutable snapshot.
    [By_event] uses producer admission identity. [Unique_post_id] rejects a
    source that is another event under the same post id, by the same identity,
    even when the snapshot also contains an exact replay.
    [Admit] inserts one new entry in stable urgency order, retaining every
    existing entry's incarnation, arrival and checkpoint evidence. *)

val with_revision : int64 -> t -> t

val peek_when :
  now:float ->
  ready:(Keeper_event_queue.stimulus -> bool) ->
  t ->
  Keeper_event_queue.stimulus option
(** Selects the first ready stimulus under strict [Immediate] priority and
    deterministic [Normal]/[Low] alternation (#31597). [now] is retained in
    the signature for caller compatibility; selection is pure and independent
    of wall-clock elapsed time. *)


val validate_pending_selection :
  selection:pending_selection ->
  t ->
  (unit, string) result
(** Read-only exact immutable selection validation. Unrelated pending entries
    and queue revisions do not invalidate the selected source. *)

val ack_pending :
  selection:pending_selection ->
  t ->
  (t, string) result
(** Compare-and-remove the exact immutable selected stimulus snapshot.
    Unrelated queue revisions and enqueues are allowed; a missing, duplicated,
    or changed selected identity fails closed. *)

val note_checkpoint_retention :
  selection:pending_selection ->
  t ->
  ((t * (pending_selection * int)), string) result
(** Count one checkpoint-yield retention on the exact selected entry and
    rewrite it with the new count. The returned selection carries the count;
    the caller's pre-bump snapshot no longer validates structurally and must
    not be reused against the queue. *)

val reprioritize_pending :
  selection:pending_selection ->
  urgency:Keeper_event_queue.urgency ->
  t ->
  (t * int64, string) result
(** Change only the exact selected source priority. A real change receives the
    next source incarnation; unrelated pending entries retain theirs. *)

val defer_pending_batch :
  selections:pending_selection list -> t -> (t * int64, string) result
(** Validate every exact selection before rotating a batch within urgency
    lanes. A selected Connector conversation moves with all its currently
    pending rows, including an unadmitted suffix, in their existing queue
    order. Other selected sources move individually. Payloads, first admission
    and retention counts are preserved; moved rows receive a new source
    incarnation. No source is acknowledged. *)

val cancel_pending_accepted :
  applied_at:float ->
  cancellation:accepted_cancellation ->
  t ->
  (t * transition_result, string) result
(** Atomically apply the exact pending cancellation. The source incarnation and
    owner generation are checked before removal. The transition is committed
    through a source-bearing WAL outbox entry by persistence. *)

val transfer_pending_accepted :
  applied_at:float ->
  transfer:accepted_transfer ->
  t ->
  (t * transition_result, string) result
(** Atomically apply the exact pending transfer. The source incarnation and owner
    generation are checked before removal, and the source-bearing WAL remains
    the replay authority until the target projection completes. *)

val ack_pending_source_terminal :
  applied_at:float ->
  source_terminal:accepted_source_terminal ->
  t ->
  (t * transition_result, string) result
(** ACK one exact pending event. Intrinsic product-terminal receipts must match
    the source payload exactly. A turn-completed receipt carries the exact
    source itself. *)

val terminalize_pending_turn_completed :
  applied_at:float ->
  selection:pending_selection ->
  t ->
  (t * transition_result, string) result
(** Commit typed completion evidence for one admitted turn with a
    deterministic operation identity derived from the exact selected queue
    snapshot. Repeating the same request after WAL projection returns its
    original receipt; a different prior disposition under that identity fails
    closed instead of replacing the first durable outcome. *)

val pending_turn_selection_withdrawn : selection:pending_selection -> t -> bool
(** [true] when the entry an admitted turn was given is no longer pending
    under its source identity and this attempt has no receipt of its own.
    Something else removed it while the turn ran -- a schedule withdrawal, a
    transfer, another terminal receipt, or a removal that writes no receipt --
    so nothing is left for that turn to settle. An entry still pending under
    the same identity, or one this attempt already settled, answers [false],
    and the turn terminal applies, replays or refuses as before. *)

val pending_cancellation_source_withdrawn :
  cancellation:accepted_cancellation -> t -> bool
(** The same question for one accepted cancellation: [true] when its source
    is no longer pending and this cancellation has no receipt, so a fold that
    read the pending list earlier has nothing left to cancel for it. *)

type admitted_selection_standing =
  | Admitted_selection_pending
  | Admitted_selection_withdrawn

val admitted_selection_standing :
  selection:pending_selection -> t -> (admitted_selection_standing, string) result
(** Dispatch-time view of one admitted selection. [Admitted_selection_withdrawn]
    is {!pending_turn_selection_withdrawn}; otherwise the exact selection is
    validated like {!validate_pending_selection}, and a changed snapshot or
    incarnation stays an error. *)

val accepted_pending_cancellation_replay :
  accepted_cancellation ->
  t ->
  (transition_receipt option, string) result
(** Look up an already committed pending cancellation by its stable operator
    operation ID and exact source-bearing transition. *)

val accepted_pending_transfer_replay :
  accepted_transfer ->
  t ->
  (transition_receipt option, string) result
(** Look up an already committed pending transfer by its stable operator
    operation ID and exact source-bearing transition. *)

val project_accepted_transfer :
  ?admitted_at:float -> accepted_transfer -> t -> (t * transfer_projection_result, string) result
(** Atomically account for one exact target-side transfer projection and
    enqueue its source only on the first projection. The durable accounting
    survives target consumption, so receipt replay cannot enqueue the same
    transferred event again. *)

val accepted_pending_source_terminal_ack_replay :
  accepted_source_terminal ->
  t ->
  (transition_receipt option, string) result

val source_terminal_receipt_of_stimulus :
  Keeper_event_queue.stimulus -> (source_terminal_receipt, string) result
(** Accept only [Hitl_resolved] and retain its exact typed terminal payload. *)

val mark_transition_projected
  :  transition_id:string
  -> retain_previous:(transition_receipt -> bool)
  -> t
  -> (t, string) result
(** Retire the sole outbox transition. The prior [last_transition] receipt
    enters [projected_dispositions] only when [retain_previous] says a
    standing asker can still re-ask it (#38527: un-re-askable receipts --
    every turn-completion ack, every superseded-occurrence cancellation --
    are dropped rather than accumulated; a delivered occurrence stays
    answerable through the reaction ledger, not this list). The predicate
    runs once during projection, after the projector materializes the
    stable [event_id]. The state transition is pure. Unknown transition
    IDs fail closed. *)

val transition_receipt_equal : transition_receipt -> transition_receipt -> bool
val replay_transition_outbox_entry : outbox_entry -> t -> (t, string) result
(** Replay one current source-bearing committed transition. *)

(** Shared immutable admission invariants used by the wire boundary. *)
val durable_transition_id : durable_disposition -> string
val durable_operation_id : durable_disposition -> string
val disposition_operation_id : transition -> string
val pending_transition_id : transition -> string
val event_id_of_transition : string -> string
val validate_accepted_cancellation : accepted_cancellation -> (unit, string) result
val validate_accepted_transfer : accepted_transfer -> (unit, string) result
val validate_accepted_source_terminal : accepted_source_terminal -> (unit, string) result
val validate_transition_for_stimuli : transition -> Keeper_event_queue.stimulus list -> (unit, string) result
