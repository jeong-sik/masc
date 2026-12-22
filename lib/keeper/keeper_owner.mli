(** Single-fiber metadata owner for one Keeper.

    Producers communicate through a bounded mailbox.  [apply_meta],
    and [exact_projection] apply backpressure when the mailbox is full;
    commands are never dropped or coalesced. Once enqueued, a request settles
    before caller cancellation can release its surrounding authority scope.
    Routine reads use {!projection} and do not enter the mailbox. *)

val mailbox_capacity : int

val install_state_change_observer : (unit -> unit) -> unit
(** Install the process-wide non-yielding observer invoked after a
    health-visible metadata, operation, turn, or shutdown projection changes.
    A metadata persistence failure or exception also notifies: the file may
    have changed before durability became uncertain. Observer failures, including a
    callback-raised cancellation when the Owner fiber is still live, are
    logged and do not change the accepted result. Cancellation of the Owner
    fiber itself propagates; if a persistence exception is already unwinding,
    that original exception takes precedence over an observer exception. *)

type store =
  { replace : Keeper_meta_contract.keeper_meta -> (unit, string) result
  ; remove : Keeper_meta_contract.keeper_meta -> (unit, string) result
  }

module Chat_operation = Keeper_chat_operation

type runtime_retry_revalidation =
  | Keep_retry_wait
  | Update_retry_wait of
      { replacement : Keeper_semantic_execution.runtime_retry
      ; next_wait : runtime_retry_wait
      }
and runtime_retry_wait = now:float -> observed:Keeper_semantic_execution.runtime_retry ->
  (runtime_retry_revalidation, string) result
(** Non-yielding live dependency observation, evaluated only while the exact
    durable retry is still current. [next_wait] becomes authoritative only
    after the replacement commits. Process restart discards these witnesses
    and preserves the persisted retry deadline. *)

type operation_projection =
  { queued_count : int
  ; oldest_queued_created_at : float option
      (** When the oldest of [queued_count] operations was admitted. *)
  ; has_claimable_queued : bool
      (** Original queued executions eligible for claim at the last Owner
          mutation or retry wake. Approval waits and cooling retries are
          excluded. Reading this projection performs no store I/O. *)
  ; channel_observation_due : bool
      (** A previous read could not establish which native rooms were
          held. The Owner retries without fencing unrelated operations. *)
  ; next_runtime_retry_wake : float option
      (** Next cooling retry deadline, sampled at the same instant as readiness.
          The Owner arms this deadline even if it has passed since sampling. *)
  ; running_operation_id : Chat_operation.Operation_id.t option
  ; terminal_count : int
  ; interrupted_count : int
  ; store_unavailable : bool
  }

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

(** Whether every process that wrote this Owner's stored native calls has
    exited. Only the registry can say [Prior_writers_exited]: it gives it to
    the first pool installed for a base path in this process image, because
    the base path lease admits a process only after the previous holder
    exited. *)
type prior_writers =
  | Prior_writers_exited
  | Prior_writers_unproven

(** Whether code that may still be running could write an active native
    call's execution. *)
type native_call_writer =
  | Writer_exited
      (** The call was Active in the store when this Owner started, restart
          settlement completed under [Prior_writers_exited] without closing
          it, and no claim in this process has bound it since. *)
  | Writer_unproven

type operation_acceptance =
  { operation : Chat_operation.t
  ; existing : bool
  ; queued_count : int
  }

type connector_acceptance =
  | Ordinary_turn of operation_acceptance
  | Channel_fork of Keeper_fork_admission.receipt

type operation_error_kind =
  | Invalid_operation_input
  | Unknown_operation
  | Operation_not_queued
  | Operation_idempotency_conflict
  | Operation_native_call_unsettled
  | Operation_store_unavailable

type error =
  | Reducer_rejected of Keeper_owner_reducer.error
  | Operation_rejected of Keeper_chat_operation_store.error
  | Store_unavailable of string
      (** A store call failed; it may have committed before it failed. *)
  | Store_fenced of string
      (** A fence raised by an earlier fault refused the command before it
          touched the store, so the command wrote nothing. *)
  | Owner_stopping
  | Owner_closed

type operation_execution =
  | Operation_deferred
  | Operation_succeeded of { outcome_ref : string }
  | Operation_failed of
      { kind : Chat_operation.failure_kind
      ; detail : string
      ; issue : Connector_laws.issue option
          (** The current execution's own classified turn failure, if published.
              An Owner failure or a restart carries no such evidence. *)
      ; outcome_ref : string option
          (** An existing producer reference is retained. When absent, Owner
              preserves the unambiguous original turn observed by this actual
              invocation, including exception/cancellation settlement. *)
      }

type operation_executor =
  sw:Eio.Switch.t ->
  keeper_name:string ->
  claim:(unit -> (Chat_operation.t option, error) result) ->
  operation_execution
(** One Owner-owned child execution. The executor must not cache an operation
    body before [claim]: [claim] is the mailbox-linearized Queued-to-Running
    boundary and returns the latest edited input. The callback belongs to
    this child only and can return at most one row. Stop, interrupt or
    return closes it before switch teardown. A later child gets its own. *)

type operation_runner =
  { ready : keeper_name:string -> bool
  ; execute : operation_executor
  ; on_execution_settled :
      keeper_name:string ->
      claimed_operation_id:Chat_operation.Operation_id.t option ->
      operations:Chat_operation.t list ->
      execution:operation_execution ->
      unit
  ; on_queued_operation_cancelled :
      keeper_name:string -> operations:Chat_operation.t list -> unit
  ; on_interrupted_by_restart :
      keeper_name:string -> operations:Chat_operation.t list -> unit
  }
(** Typed admission for the durable operation drain. [ready] must be a
    non-yielding in-memory read. When it returns [false], the FIFO head remains
    Queued and no child is started. The producer that makes the dependency
    ready must call {!wake_operation_drain}. Cooling runtime continuations alone
    recheck their live dependency witness at the Keeper observation interval.

    [on_execution_settled] runs after the child's effects have ended and the
    Owner has committed its accepted settlement. [operations] is the complete,
    ordered batch read directly from this Owner's store, including immutable
    terminal facts and each member's original input digest (the execution
    owner's aggregate digest remains on the claimed operation). The callback
    must not re-enter this Owner or look up a new
    admission capability. It projects retained facts idempotently; its failure
    cannot undo them. Failed operations are available through
    {!failed_operations_at_start} for restart projection recovery. Deferred
    executions may have no terminal and must not be projected as completed.

    [on_queued_operation_cancelled] runs after {!cancel_queued_operation}
    commits and before it answers. No child ran, so [on_execution_settled]
    never sees this settlement. [operations] is the cancelled operation's
    batch read back from this Owner's store: the operation alone, or every
    member the cancel settled with it. The same rules hold: no re-entry, no
    new admission, idempotent projection whose failure undoes nothing.

    [on_interrupted_by_restart] runs after a process restart settles the
    turns it cut off: at {!start} for those it fails at once, and in
    {!complete_restart_settlement} for those whose native-call journal it
    read. No child ran, so [on_execution_settled] never sees them.
    [operations] is every batch that settlement failed, read back from this
    Owner's store, one after another: every row is Failed, none Running. It
    is never an older Failed row: those are in {!failed_operations_at_start}.
    At {!start} the hook runs before the Owner is returned or registered.
    The same rules hold. *)

type t

val start
  :  sw:Eio.Switch.t
  -> base_path:string
  -> store:store
  -> operation_store_path:string
  -> session_root:string
  -> now:(unit -> float)
  -> operation_runner:operation_runner option
  -> keeper_name:string
  -> initial_meta:Keeper_meta_contract.keeper_meta option
  -> (t, error) result

val start_supervised
  :  on_bulkhead_fault:(t -> exn -> unit)
  -> sw:Eio.Switch.t
  -> base_path:string
  -> store:store
  -> operation_store_path:string
  -> session_root:string
  -> now:(unit -> float)
  -> operation_runner:operation_runner option
  -> keeper_name:string
  -> initial_meta:Keeper_meta_contract.keeper_meta option
  -> (t, error) result
(** [base_path] identifies the workspace for waiting-inventory events.
    [session_root] is the workspace's session root
    ({!Keeper_fs.session_store_path}). After each store commit the Owner
    removes, under it, the retained checkpoints that commit released
    ({!Keeper_chat_operation_store.take_released_checkpoints}).

    Active calls inherited from another process remain Running until
    {!complete_restart_settlement} reads their journals with the application
    runtime. The composition must complete that step before starting Keeper
    loops. These rows are not initial failed-operation projections. *)

val projection : t -> Keeper_owner_reducer.projection
(** Lock-free immutable snapshot. *)

val meta_write_unsettled : t -> bool
(** Whether a meta write of this Owner ended without a known outcome: the
    store returned an error, or the write raised. The meta file may then hold
    the value that write carried while {!projection} keeps the value before
    it, and no later commit closes the gap before a restart.

    While this is [false], the file and the projected meta differ only inside
    a commit, which writes the file first and publishes the projection before
    it announces the row. Outside one, the file holds the snapshot encoding of
    the projected meta once the Owner has written, and the bytes the Owner
    was started from before that.

    Lock-free. The Owner sets it before it announces the Keeper's row, so a
    reader woken by that announcement already sees [true]. It is never
    cleared. *)

val operation_projection : t -> operation_projection
(** Lock-free immutable operation inventory. *)

val wake_operation_drain : t -> (unit, error) result
(** Reconsider existing Queued rows after the operation runner's dependency
    becomes ready. This command never changes sequence or state itself.

    An idle Owner whose operation store became unavailable first closes and
    reopens the existing database and continues from its durable queued and
    terminal rows. Metadata and integrity faults stay fenced. The same wake
    settles each Running row that no chat child holds, as boot does: a row with
    a durable continuation is queued again, and the rest fail as
    [Store_unavailable] and reach the runner's [on_execution_settled]. This
    call never replays a failed mutation. *)

val turn_in_flight : t -> turn_in_flight option
(** Lock-free immutable projection of the single Owner-owned child turn. *)

val busy : t -> bool
(** Lock-free. A turn runs or an operation waits. A channel reply and a
    station invitation branch only then; otherwise they join this queue. *)

val shutdown_operation_id : t -> Keeper_shutdown_types.Operation_id.t option
(** Lock-free immutable projection of the lifecycle shutdown reservation. *)

val autonomous_block_kind : autonomous_block -> string
val autonomous_block_to_string : autonomous_block -> string
val autonomous_block_to_yojson : autonomous_block -> Yojson.Safe.t

val run_autonomous_turn
  :  t
  -> (unit -> 'a)
  -> ([ `Ran of 'a | `Busy of autonomous_block | `Interrupted ], error) result
(** Request one autonomous turn from the Owner. The request is the autonomous
    line's input (RFC a-keeper-takes-every-waiting-message-in-one-turn
    4.1-3); the Owner reads nothing else to decide that the line has a turn
    to start. The callback runs in the Owner's child switch, while the actor
    remains responsive.

    A free slot starts the turn at once, unless a queued chat contends for it
    and the chat line is owed the turn (see {!turn_in_flight}). When another
    turn holds the slot, the Owner keeps the request and starts it when the
    autonomous line's turn comes; the call returns when that turn ends. The
    Owner keeps one request: a second one while one is kept returns [`Busy].
    A cancelled caller leaves and withdraws a kept request.

    A Queued chat whose runner is not ready does not block autonomous
    admission. A shutdown reservation, paused admission or a stopping Owner
    answers a kept request when it arrives. Owner-directed cancellation returns
    [Error Owner_stopping]; its private child-stop signal never escapes this
    boundary. An operator interrupt of the running turn ({!interrupt_turn})
    returns [`Interrupted]: the child switch was failed with that exception,
    so the callback's own return value is not available. *)

val run_maintenance_if_idle
  :  ?defer_to_chat:bool
  -> t
  -> (unit -> 'a)
  -> ([ `Ran of 'a | `Busy of autonomous_block ], error) result
(** Mailbox-linearized exclusive maintenance attempt. [defer_to_chat] fences
    background work behind queued/running chat and unavailable operation stores. *)

val begin_shutdown
  :  t
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (begin_shutdown_result, error) result

val rollback_shutdown
  :  t
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (rollback_shutdown_result, error) result

val restore_shutdown
  :  t
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (restore_shutdown_result, error) result

val transition_shutdown
  :  t
  -> from_operation_id:Keeper_shutdown_types.Operation_id.t
  -> to_operation_id:Keeper_shutdown_types.Operation_id.t option
  -> (transition_shutdown_result, error) result

val await_idle_after_shutdown : t -> (unit, error) result
(** Return after the Owner child that preceded the shutdown reservation has
    completed. The actor remains responsive while the caller waits. *)

val exact_projection
  :  t
  -> (Keeper_owner_reducer.projection, error) result
(** Mailbox-linearized projection for mutation and exact-operation paths. *)

val apply_meta
  :  t
  -> Keeper_owner_reducer.meta_command
  -> (Keeper_meta_contract.keeper_meta option, error) result

val create_from_input_birth : t -> Keeper_meta_contract.keeper_meta ->
  Keeper_input_birth.seed -> (Keeper_meta_contract.keeper_meta option, error) result
(** Empty-actor creation only. Validates the exact live creation seed, registers
    its retained input predecessor without changing the prior-history floor,
    then publishes metadata before allowing a child to start. A registration
    followed by metadata failure remains durable evidence, never success or
    dispatch. Uncertain store outcomes are returned without replay. *)

val exact_operation
  :  t
  -> Chat_operation.Operation_id.t
  -> (Chat_operation.t option, error) result

(** {!Keeper_chat_operation_store.operations_beginning_with} on this Owner's
    store. [counted] must be pure: it runs inside the Owner's store call. *)
val operations_beginning_with
  :  t
  -> prefix:Chat_operation.Operation_id.t
  -> counted:(source:Yojson.Safe.t -> bool)
  -> (Keeper_chat_operation_store.id_prefix_match, error) result

(** Durable [Failed] records, including batch members
    and earlier starts. The registry retries their idempotent journal and
    transcript projections; the owner has no transcript of its own. *)
val failed_operations_at_start : t -> Chat_operation.t list

val complete_restart_settlement :
  t ->
  prior_writers:prior_writers ->
  journal_terminal:(Keeper_chat_operation_store.restart_native_call ->
    (Agent_core.Agent.execution_terminal_disposition option, string) result) ->
  (Chat_operation.t list, error) result
(** Complete this Owner's deferred Active startup calls in its Eio mailbox,
    after the application execution runtime is ready and before Keeper loops
    start. Journal reads precede the identity-checked Store transaction. A call
    whose journal cannot be read is closed as an unknown effect and its
    operation fails; it is not requeued. Repeat completion returns no rows and
    never settles a later live child. Returns
    the confirmed Failed batch rows for the registry's startup projections,
    including compositions without a live operation runner. A failed
    startup Store commit closes this actor; the registry fences its exact
    handle as unavailable, independently of other Keepers. Under
    [Prior_writers_exited] every call that was Active when this Owner started,
    that the first completion does not close and that no claim has bound
    answers [Writer_exited] in {!native_call_writer} until a claim binds it:
    the calls this completion requeues, and the calls an earlier restart
    requeued that nothing claimed. A repeat completion admits none. *)

(** Durable cooperative checkpoint continuation, independent of provider retry. *)
val direct_checkpoint : t -> operation_id:Chat_operation.Operation_id.t -> (Keeper_semantic_execution.gate_checkpoint option, error) result
val direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> (Keeper_native_call.state, error) result

(** Who may still write the call [call_id]. Process memory only: a committed
    {!bind_direct_native_call} of the call makes it [Writer_unproven]. *)
val native_call_writer : t -> call_id:string -> (native_call_writer, error) result

type current_input_checkpoint =
  { trace_id : Keeper_id.Trace_id.t
  ; session_root : string
  ; observation : Keeper_chat_operation_store.input_checkpoint_observation }
val current_input_checkpoint : t -> (current_input_checkpoint, error) result
(** Capture this Owner's current trace, original workspace root and durable
    input relation in one mailbox read. This immutable observation is not
    response, continuation or filesystem mutation authority. Missing metadata
    and store failure remain errors; canonical files are not a fallback. *)

type history_clear_writer
val begin_history_clear : t -> (history_clear_writer, error) result
(** Capture a fresh clear authority in the current inherited Maintenance child,
    under the journal's sticky operation fence and full unsettled-state guard.
    Admission refuses stopping/shutdown. This alone performs no clear effect. *)
val history_clear_authority : history_clear_writer -> Keeper_history_clear.authority
val commit_history_clear : t -> writer:history_clear_writer ->
  receipt:Keeper_history_clear.receipt -> (unit, error) result
(** Record an already confirmed filesystem clear through that same original
    maintenance child, including while the Owner drains. Recheck trace, opaque
    authority identity, unsettled state and exact input CAS. An uncertain result
    remains Error; never blindly retry its witness or append a restart marker. *)

type input_checkpoint_writer
(** Opaque witness for this Owner's current non-maintenance child and the
    exact input predecessor it observed before dispatch. Capture/publication
    require the caller's inherited Owner child binding. It grants checkpoint
    publication only, not host input response or continuation admission. *)
val begin_input_checkpoint : t -> trace_id:Keeper_id.Trace_id.t ->
  (input_checkpoint_writer, error) result
val input_checkpoint_reference : input_checkpoint_writer -> Keeper_checkpoint_ref.t option
(** None means this trace has no recorded input observation. Some may name a
    payload with pending_input=None; consumed evidence is never unobserved. *)
val input_checkpoint : t -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_chat_operation_store.input_checkpoint_observation, error) result
val advance_autonomous_input_checkpoint : ?allow_turn_reset:bool -> t ->
  writer:input_checkpoint_writer ->
  checkpoint:Keeper_checkpoint_ref.t -> (input_checkpoint_writer, error) result
val advance_direct_input_checkpoint : ?allow_turn_reset:bool -> t ->
  writer:input_checkpoint_writer ->
  operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t -> checkpoint:Keeper_checkpoint_ref.t ->
  (input_checkpoint_writer, error) result
(** Revalidate current trace, original child token and lane in the mailbox,
    then compare the predecessor inside the journal transaction. Direct input
    and native checkpoint advance atomically. A cancelled child can still
    record its receipt while Owner stops; a new writer cannot be admitted.
    Stale witnesses refuse, uncertain commits remain Error, and callers must
    reconcile both durable relations before any further publication. *)
val bind_retired_input_cut : t -> writer:input_checkpoint_writer ->
  operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t ->
  cut:Keeper_input_history_cut.binding -> (input_checkpoint_writer, error) result
(** Admit a new call and the exact retired-response cut together. This requires
    the current direct child and refuses stopping/shutdown admission. *)
(** Admit a native call for dispatch: a fresh one, a replacement for a retired
    one, or the same call again when its scope resumes. A stopping Owner refuses
    it with [Owner_stopping]. Checkpoint and terminal receipts are still
    accepted while it stops. *)
val bind_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t -> (unit, error) result
val checkpoint_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t -> checkpoint:Keeper_checkpoint_ref.t -> (unit, error) result
val terminal_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> disposition:Agent_core.Agent.execution_terminal_disposition -> (unit, error) result
val defer_direct_checkpoint : ?receipt_waits:Keeper_semantic_execution.receipt_obligation list -> t ->
  operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  checkpoint:Keeper_semantic_execution.gate_checkpoint -> (Chat_operation.t, error) result
(** [receipt_waits] ends the turn on background receipts: the requests join the
    execution's owner record in the same transaction (see
    {!Keeper_chat_operation_store.defer_direct_checkpoint}). *)
val receipt_arrived : t -> request_id:string ->
  resolution:Keeper_semantic_execution.receipt_resolution ->
  (Keeper_chat_operation_store.receipt_resolution_outcome, error) result
(** Tells the Owner that the request's receipt is in the outbox, or that its
    source is gone. The Owner finds the execution that owns the request and
    starts a claim when its last pending receipt arrived. A repeated or late
    notice changes nothing. *)
val settle_lost_receipt : t -> request_id:string -> retain:(unit -> (unit, string) result) ->
  (Keeper_chat_operation_store.receipt_resolution_outcome, error) result
(** Settles a wait whose run ended with no receipt. When the request's entry is
    still [Pending], the Owner runs [retain], which writes the receipt, and then
    resolves the entry as [Source_lost]; otherwise it writes nothing and answers
    [Receipt_already_arrived] or [Receipt_without_owner]. Both steps run in one
    Owner command, so a receipt that arrived and was read in the meantime is
    never answered by a second one. A failed [retain] is an [Error] that leaves
    the entry [Pending]. *)
type input_response_error =
  | Response_owner_error of error
  | Response_installation_error of Keeper_input_wait_response.installation_error
  | Response_intent_error of
      { prepared_intent : Keeper_semantic_execution.input_response_intent
      ; cause : error
      }
  | Response_commit_unconfirmed of
      { installed_checkpoint : Keeper_checkpoint_ref.t
      ; cause : error
      }
(** Preserve the original typed failure. Owner lifecycle failure does not prove
    physical effects were absent. Installation outcomes retain their original
    evidence. Intent journal uncertainty occurs before canonical mutation and
    retains the exact prepared W/S/C response fact. A commit failure after a
    sealed installation receipt also retains
    its exact consumed checkpoint, whether the journal committed or not. *)
val input_response_error_to_string : input_response_error -> string
val respond_direct_input_wait : t -> net:Eio_context.eio_net ->
  operation_id:Keeper_chat_operation.Operation_id.t -> observed:Keeper_semantic_execution.input_wait ->
  response:Agent_core.Hooks.elicitation_response ->
  ([ `Accepted | `Busy of autonomous_block ], input_response_error) result
(** Explicit response under an exclusive original Owner maintenance child. Busy
    means no response effects began. Acceptance consumes the exact wait/input
    witness and enables only the original operation continuation. Partial file
    installation or uncertain journal acknowledgement remains Error. *)
val direct_input_wait : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_wait option, error) result
val direct_input_restart : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, error) result
val defer_direct_input_wait : t -> operation_id:Chat_operation.Operation_id.t ->
  request:Agent_core.Agent_input_request.t ->
  (Chat_operation.t, error) result
(** Only the original executing chat child may defer its operation. The Owner
    derives the complete pending request from its exact retained input payload,
    checks the original trace, invocation and repetition scope, then
    compares every field of the visible [request] against that canonical
    request before committing native retirement and waiting together. A mismatch
    leaves the operation, native receipt and input relation unchanged. The caller
    cannot supply the stored question or use canonical/history fallback;
    an uncertain result grants no retry authority.
    Reads/receipt publication can reach the existing draining Owner. *)
val resume_direct_checkpoint : t -> operation_id:Chat_operation.Operation_id.t ->
  observed:Keeper_semantic_execution.gate_checkpoint -> (unit, error) result

val direct_runtime_retry : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.runtime_retry option, error) result
val defer_direct_runtime_retry : ?retry_wait:runtime_retry_wait -> t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> continuation:Keeper_semantic_execution.runtime_retry ->
  (Chat_operation.t, error) result
(** A cooling retry can advance the Owner's pending observation wake. A later
    retry does not postpone an earlier wake. This schedules observation only;
    the durable retry deadline and exact dependency witness still authorize
    eligibility. *)
val resume_direct_runtime_retry : t -> operation_id:Chat_operation.Operation_id.t ->
  observed:Keeper_semantic_execution.runtime_retry -> (unit, error) result

val defer_direct_input_restart : t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> restart:Keeper_semantic_execution.input_restart ->
  (Chat_operation.t, error) result
(** Queue a running operation whose turn stalled before it saved any tool
    result, to run again from its admitted input once the restart's earliest
    start has passed. The Owner re-offers it at that time, also after a
    restart of the process. *)
val begin_direct_input_restart : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, error) result
(** For a claimed operation: [Some restart] when it was queued by
    {!defer_direct_input_restart}, now running again; [None] otherwise. *)

val pause_and_interrupt : ?expected_control_token:string -> t -> interrupt_target -> (pause_result * string, error) result
val interrupt_turn : ?expected_control_token:string -> t -> interrupt_target -> (pause_result * string, error) result
(** Stop an exact current execution or invalidate a pending admission without
    pausing the Keeper. Admission remains open for queued and future operations
    unless explicitly paused by an operator latch. *)
val chat_control_token : t -> string
val submit_interactive_operation : t -> operation_id:Chat_operation.Operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t -> intent:interactive_intent -> (operation_acceptance * interactive_receipt, error) result
(** Admit in durable FIFO queue order, then apply the supplied exact control
    intent within the same mailbox command. Interactive admission itself does
    not reorder queued work; explicit queue-priority operations can do so.
    Replayed admissions and stale control tokens perform no control effects.
    An applied intent whose [target] interrupted the running turn
    ([interrupt] is [Some Operation_interrupt_signalled]) also gives the chat
    line the next turn the two lines contend for (see {!turn_in_flight}). *)
val run_next_operation : ?priority_predecessors:Chat_operation.Operation_id.t list ->
  t -> operation_id:Chat_operation.Operation_id.t ->
  observed:interrupt_target option -> (run_next_result, error) result
(** Prioritize a queued operation. [priority_predecessors] keeps automatic
    priority after the latest still-queued earlier request. Omission retains
    explicit run-next's absolute-front behavior. An operator pause can refuse
    the request; invalid or unavailable queued operations return an error.
    An applied run-next gives the chat line the next turn the two lines
    contend for, ahead of a parked {!run_autonomous_turn} offer (see
    {!turn_in_flight}). *)

val submit_connector_operation :
  t -> operation_id:Chat_operation.Operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t ->
  offer:Keeper_fork_admission.offer option -> (connector_acceptance, error) result

val submit_operation
  :  t
  -> operation_id:Chat_operation.Operation_id.t
  -> source:Yojson.Safe.t
  -> input:Yojson.Safe.t
  -> (operation_acceptance, error) result

val list_queued_operations
  :  t
  -> after_sequence:int64 option
  -> limit:int
  -> (Chat_operation.t list, error) result

val edit_queued_operation
  :  t
  -> operation_id:Chat_operation.Operation_id.t
  -> input:Yojson.Safe.t
  -> (Chat_operation.t, error) result

val move_queued_operation_to_end
  :  t
  -> Chat_operation.Operation_id.t
  -> (Chat_operation.t, error) result

val cancel_queued_operation
  :  t
  -> Chat_operation.Operation_id.t
  -> (Chat_operation.t, error) result
(** If the operation's execution can still publish chat events, the Owner waits
    for that child to finish before committing cancellation. A caller can stop
    waiting after sending the command; the Owner still runs it. *)

type operation_stop =
  | Stopped_operations of { interrupted : bool; cancelled : int }
  | Stop_unconfirmed of string

type pending_stop

val begin_operation_stop
  :  t
  -> matches:(Yojson.Safe.t -> bool)
  -> authorize:(unit -> (bool, string) result)
  -> (pending_stop, error) result
(** Select queued and running executions in one mailbox step. [matches] must
    accept every source of a shared execution. [authorize] runs immediately
    before each effect, including a cancellation after child teardown. Loss
    of authority ends the walk, uncertainty returns [Stop_unconfirmed].
    Both callbacks must tolerate a store worker and never re-enter the Owner.
    The admission lock covers this step, including any interrupt. *)

val await_operation_stop : pending_stop -> (operation_stop, error) result
(** Wait outside the admission lock. A publishing child may have requeued
    its execution, including during interruption. The Owner settles that
    cancellation before starting another child, even if the caller leaves. *)

val batch_operations : t -> Chat_operation.Operation_id.t -> (Chat_operation.t list, error) result
val claim_next_operation : t -> (Chat_operation.t option, error) result
(** Manual claim on a free Owner. When a child holds the slot only that
    chat executor's [claim] callback can take the next operation. *)

val succeed_running_operation
  :  t
  -> operation_id:Chat_operation.Operation_id.t
  -> outcome_ref:string
  -> (Chat_operation.t, error) result

val begin_stopping : t -> (unit, error) result
(** Reject new mutation and submit commands, cancel an active child turn, and
    return only after its terminal operation transition has been attempted. *)
(** Reject future external commands. *)

val error_to_string : error -> string
val operation_error_kind : Keeper_chat_operation_store.error -> operation_error_kind

module For_testing : sig
  val commit_metadata_transition :
    base_path:string -> keeper_name:string -> store -> Keeper_owner_reducer.transition ->
    (Keeper_owner_reducer.state, error) result
  (** Exercise the Owner's persistence exception boundary without a mailbox. *)

  val observe_state_changes : sw:Eio.Switch.t -> (unit -> unit) -> unit
  (** Compose a non-yielding test observer with the installed observer until
      switch release. For serial test scopes; preserves the prior observer. *)

  val mailbox_depth : t -> int

  (** The race {!request} runs to hand a command to the mailbox: [`Enqueued]
      once the mailbox has taken it, even when [closed] resolved in the same
      scheduler pass; [`Closed] only when it had not. *)
  val enqueue_unless_closed :
    'a Eio.Stream.t -> 'a -> closed:unit Eio.Promise.t -> [ `Enqueued | `Closed ]
end

val direct_gate_state : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_wait_state option, error) result
val direct_gate_obligations : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_obligation list, error) result
val defer_direct_gate : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  waiting:Keeper_semantic_execution.gate_wait -> (Chat_operation.t, error) result
val resolve_direct_gate : t -> operation_id:Chat_operation.Operation_id.t ->
  resolution:Keeper_semantic_execution.gate_resolution -> (Chat_operation.t, error) result
val resume_direct_gate : t -> operation_id:Chat_operation.Operation_id.t ->
  waiting:Keeper_semantic_execution.gate_wait -> resolution:Keeper_semantic_execution.gate_resolution -> (unit, error) result

val direct_gate_waits : t -> ((Chat_operation.Operation_id.t * Keeper_semantic_execution.gate_wait_state) list, error) result
val discharge_direct_gate : t -> operation_id:Chat_operation.Operation_id.t ->
  obligation:Keeper_semantic_execution.gate_obligation -> (unit, error) result

val defer_direct_gate_reconciliation : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  binding:Keeper_semantic_execution.gate_binding -> diagnostic:string -> (Chat_operation.t, error) result

val direct_gate_binding : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_binding option, error) result

val direct_gate_bindings : t -> ((Chat_operation.Operation_id.t * Keeper_semantic_execution.gate_binding) list, error) result
val reconcile_direct_gate_binding : t -> operation_id:Chat_operation.Operation_id.t ->
  binding:Keeper_semantic_execution.gate_binding -> waiting:Keeper_semantic_execution.gate_wait -> (unit, error) result

val direct_preparation_wait : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_chat_operation_store.preparation_wait_observation option,error) result
val wait_direct_preparation : t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> observed:Keeper_semantic_execution.gate_checkpoint ->
  failure:Agent_core.Error.t -> (Chat_operation.t,error) result
(** Requires the inherited exact executing child and a positive typed guidance
    preparation failure. No generic Config/transport failure grants this action. *)

(** [Store_unavailable] can leave an explicitly authorized retry committed.
    Storage recovery may admit that same operation; reread its state and
    preparation wait before issuing another revision-checked retry. *)
val retry_direct_preparation : t -> operation_id:Chat_operation.Operation_id.t ->
  expected_revision:int64 -> execution_digest:string -> (Chat_operation.t,error) result

val enter_direct_preparation : t -> operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string -> (unit,error) result
