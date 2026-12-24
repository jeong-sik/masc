(** The one turn slot of a Keeper: which lane holds it, what keeps an autonomous turn out of it, and what an interrupt or a shutdown finds there. *)

module Chat_operation = Keeper_chat_operation

type operation_interrupt_result =
  | Operation_interrupt_signalled
  | Operation_not_current of
      { running_operation_id : Chat_operation.Operation_id.t option }
  | Operation_settling
  | Operation_maintenance_running
  | Operation_slot_held_by_autonomous_turn
  | Operation_interrupt_failed of string
(** Result of a mailbox-linearized compare-and-interrupt. A stale caller can
    never signal a newer operation: the expected name is compared against the
    slot the Owner holds before its exact child cancel capability is invoked.
    [Operation_settling] means the named execution has already returned and
    only its durable settle is pending: nothing is left to cancel, and the slot
    is released when that settle completes (a settle hook that blocks keeps it
    held with no cancel handle). [Operation_maintenance_running] means the slot
    is held by a maintenance run, an internal transaction whose caller expects
    a value or a typed error; a chat stop names it and cancels nothing.
    [Operation_slot_held_by_autonomous_turn] means the named operation id still
    reads as running but the slot is held by an autonomous cycle, which that id
    does not name: nothing is cancelled and the row is not settled, so a
    Running row whose child already ended stays Running until its settle
    succeeds. This result only protects the autonomous cycle. *)

type pause_result = Interrupt_result of operation_interrupt_result | Pending_admission_paused

type interrupt_target =
  | Observed_turn of { interrupt_token : Keeper_interrupt_token.t }
  | Direct_operation of Chat_operation.Operation_id.t
(** The two names a client can give the execution it wants stopped: the token
    the Owner published with the turn slot ({!turn_in_flight}), or the id of
    the chat operation the child is running. Both are compared against Owner
    state only. The inner agent switch a turn registers in {!Keeper_registry}
    ends before the child does and is not a stop handle. *)

type run_next_result =
  | Run_next_paused
  | Run_next_applied of { signalled : bool; interrupt_error : string option }

type interactive_outcome = Applied | Stale_control | Paused | Replayed

type interactive_receipt =
  { outcome : interactive_outcome; chat_control_token : string
  ; interrupt : operation_interrupt_result option; resumed : bool }
(** [interrupt] is what the intent's target came to: [None] when no
    interrupt was tried, because the intent named no target or the outcome
    is not [Applied]. *)

type interactive_intent = { control_token : string; target : interrupt_target option }

type turn_lane =
  | Autonomous
  | Chat_operation
  | Maintenance

type turn_in_flight =
  { lane : turn_lane
  ; started_at : float
  ; interrupt_token : Keeper_interrupt_token.t
        (** Minted with the slot and dropped with it: the name
            {!interrupt_turn} compares. A running turn never lacks one. *)
  }
(** At most one turn runs per Keeper, across all three lanes. The Owner holds
    that slot; {!Keeper_turn_dispatch_authority} states the same boundary from
    the other side ("Keeper Owner owns scheduling and single-running
    admission") and carries no per-Keeper mutex of its own.

    What the slot protects is a single-writer invariant. A turn drives the
    per-Keeper turn FSM through [Keeper_registry.set_turn_phase], which
    resolves every transition against the current phase and raises
    [Turn_phase_transition_violation] for a forbidden one. Two turns on one
    Keeper would each transition from whatever the other left behind, so
    concurrency here does not corrupt state quietly — it raises, and the
    violation counter [masc_fsm_guard_violation_total] records it. Measured
    over 2026-08-10..12 on the live fleet: 162,813 turn-phase transitions and
    0 violations.

    The exclusion is an invariant, and so is the order in which the two lines
    that contend for a freed slot get it. The chat line and the autonomous
    line alternate: when both have a turn to start, the slot goes to the line
    that did not take the last turn. An operator who runs a message next
    ({!run_next_operation}, or {!submit_interactive_operation} that
    interrupts the running turn) gives the chat line the next turn instead,
    once; the chat line still claims in queue order. The Owner
    holds both lines' turns — the
    chat executor of {!operation_runner} and a parked
    {!run_autonomous_turn} offer — and starts the chosen one itself. A
    running turn is never ended for the other line, an autonomous turn that
    admits no row still counts as that line's turn, and a maintenance run
    belongs to neither line. Which line went last lives in Owner memory and
    is not stored; a restarted Owner owes neither line a turn. An admission
    policy that changes this order must keep the invariant above, not merely
    the counter. *)

(** Wire spelling of a {!turn_lane} ("autonomous" / "chat_operation" /
    "maintenance"). Every projection that serializes a lane reads this one
    mapping; consumers must not re-spell the variants locally. *)
val turn_lane_to_string : turn_lane -> string

type autonomous_block =
  | Turn_busy of turn_in_flight option
  | Admission_paused
  | Shutdown_requested of Keeper_shutdown_types.Operation_id.t

type shutdown_reservation =
  { operation_id : Keeper_shutdown_types.Operation_id.t
  ; in_flight : turn_in_flight option
  }

type begin_shutdown_result =
  | Shutdown_reserved of shutdown_reservation
  | Shutdown_already_reserved of shutdown_reservation

type rollback_shutdown_result =
  | Shutdown_rolled_back
  | Shutdown_not_reserved
  | Shutdown_reserved_by_other of Keeper_shutdown_types.Operation_id.t

type restore_shutdown_result =
  | Shutdown_restored
  | Shutdown_already_restored
  | Shutdown_restore_conflict of Keeper_shutdown_types.Operation_id.t

type transition_shutdown_result =
  | Shutdown_transition_applied
  | Shutdown_transition_already_applied
  | Shutdown_transition_reserved_by_other of Keeper_shutdown_types.Operation_id.t

val autonomous_block_kind : autonomous_block -> string

val autonomous_block_to_string : autonomous_block -> string

val autonomous_block_to_yojson : autonomous_block -> Yojson.Safe.t

type 'a autonomous_response =
  | Autonomous_ran of 'a
  | Autonomous_busy of autonomous_block
  | Autonomous_raised of exn * Printexc.raw_backtrace

val turn_in_flight_equal : turn_in_flight option -> turn_in_flight option -> bool

val shutdown_operation_id_equal : Keeper_shutdown_types.Operation_id.t option -> Keeper_shutdown_types.Operation_id.t option -> bool

val send_interrupt : (unit -> 'a) -> (unit, string) result

val signal_interrupt : (unit -> 'a) -> operation_interrupt_result
