(** Typed sender authority driving producer-selected wake timing. *)
type sender_kind =
  | Human_sender
  | Connector_sender
  | Keeper_sender
  | Own_async_sender
  | System_sender

(** Closed classification of Keeper inbound stimuli. *)
type input_kind =
  | Direct_message
  | Board_mention_or_reply
  | Board_broadcast
  | Board_reaction_or_vote
  | Board_attention_ambient
  | Delegate_completion
  | Own_async_completion
  | Task_cancelled_or_rejected
  | Task_outcome_approved
  | Scheduled_wake
  | Workspace_broadcast

(** Producer-selected wake policy (#54342):
    - [Now]: wake immediately (or steer if a turn is already active).
    - [At_tick]: coalesce onto the Keeper's deterministic staggered tick grid.
    - [Carry]: persist the input without notifying the Keeper. An independently
      opened turn can carry it. At a due periodic boundary, a queued approved
      Task or a patchbay event its cable carried is served even when
      spontaneous activity is disabled for the Keeper
      (RFC keeper-reaction-and-queue §4.2 and §5.5). *)
type stimulus_wake_policy =
  | Now
  | At_tick
  | Carry

val stimulus_wake_policy_of :
  input_kind:input_kind -> sender_kind:sender_kind -> stimulus_wake_policy

val task_verdict_wake_policy :
  input_kind:input_kind -> Masc_domain.completion_authority -> stimulus_wake_policy
(** Use the verdict's recorded authority when choosing its wake timing. *)

val cancellation_wake_policy : Keeper_heartbeat_laws.canceller -> stimulus_wake_policy
(** When a Task cancellation wakes the Keeper that filed the Task: [Now] for an
    operator and for an agent that is no Keeper, [At_tick] for a Keeper and for
    the system. *)

val urgency_of_stimulus_wake_policy :
  stimulus_wake_policy -> Keeper_event_queue.urgency

val stimulus_wake_policy_of_urgency :
  Keeper_event_queue.urgency -> stimulus_wake_policy
(** Inverse of {!urgency_of_stimulus_wake_policy}: the wake a recorded urgency
    stands for. *)

val effective_urgency : Keeper_event_queue.stimulus -> Keeper_event_queue.urgency
(** Verdicts carry the authority that owns their wake timing. Other inputs
    retain the timing their producer recorded. The queued row stays intact. *)

val carried : Keeper_event_queue.stimulus -> bool
(** Whether the row opens no turn of its own: a patchbay cable's event whose
    cable chose [carry], or a Task outcome whose verdict the policy table
    carries. Such a row is served at a due periodic boundary, or by a turn
    that runs for another reason. Every other row gives the cycle that reads
    it a reason for a turn, whatever urgency it was queued with. *)
