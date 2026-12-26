(** Single-fiber metadata owner for one Keeper.

    Producers communicate through a bounded mailbox.  [apply_meta],
    and [exact_projection] apply backpressure when the mailbox is full;
    commands are never dropped or coalesced. Once enqueued, a request settles
    before caller cancellation can release its surrounding authority scope.
    Routine reads use {!projection} and do not enter the mailbox. *)

module Chat_operation = Keeper_chat_operation

val mailbox_capacity : int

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

type t

val start
  :  sw:Eio.Switch.t
  -> base_path:string
  -> store:Keeper_meta_commit.store
  -> operation_store_path:string
  -> session_root:string
  -> now:(unit -> float)
  -> operation_runner:Keeper_operation_runner.operation_runner option
  -> keeper_name:string
  -> initial_meta:Keeper_meta_contract.keeper_meta option
  -> (t, Keeper_owner_error.error) result

val start_supervised
  :  on_bulkhead_fault:(t -> exn -> unit)
  -> stored_answer:(Chat_operation.t list -> string option)
  -> sw:Eio.Switch.t
  -> base_path:string
  -> store:Keeper_meta_commit.store
  -> operation_store_path:string
  -> session_root:string
  -> now:(unit -> float)
  -> operation_runner:Keeper_operation_runner.operation_runner option
  -> keeper_name:string
  -> initial_meta:Keeper_meta_contract.keeper_meta option
  -> (t, Keeper_owner_error.error) result
(** [base_path] identifies the workspace for waiting-inventory events.
    [session_root] is the workspace's session root
    ({!Keeper_fs.session_store_path}). After each store commit the Owner
    removes, under it, the retained checkpoints that commit released
    ({!Keeper_chat_operation_store.take_released_checkpoints}).

    [stored_answer] is asked about a batch that a stop, a restart or an outage
    of the operation store cut off, when no fiber of its turn is left and
    before the batch is failed. It returns the outcome reference of the answer
    the batch already has ({!Keeper_chat_stored_answer.hand_over}); the batch
    then succeeds with it. It must not call this Owner. {!start} knows of no
    answers.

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

val operation_projection : t -> Keeper_operation_inventory.operation_projection
(** Lock-free immutable operation inventory. *)

val wake_operation_drain : t -> (unit, Keeper_owner_error.error) result
(** Reconsider existing Queued rows after the operation runner's dependency
    becomes ready. This command never changes sequence or state itself.

    An idle Owner whose operation store became unavailable first closes and
    reopens the existing database and continues from its durable queued and
    terminal rows. Metadata and integrity faults stay fenced. The same wake
    settles each Running row that no chat child holds, as boot does: a row whose
    answer the [stored_answer] of {!start_supervised} knows succeeds, a row with
    a durable continuation is queued again, and the rest fail as
    [Store_unavailable]. What ended reaches the runner's
    [on_execution_settled]. This call never replays a failed mutation. *)

val turn_in_flight : t -> Keeper_turn_slot.turn_in_flight option
(** Lock-free immutable projection of the single Owner-owned child turn. *)

val busy : t -> bool
(** Lock-free. A turn runs or an operation waits. A channel reply and a
    station invitation branch only then; otherwise they join this queue. *)

val shutdown_operation_id : t -> Keeper_shutdown_types.Operation_id.t option
(** Lock-free immutable projection of the lifecycle shutdown reservation. *)

val run_autonomous_turn
  :  t
  -> (unit -> 'a)
  -> ([ `Ran of 'a | `Busy of Keeper_turn_slot.autonomous_block | `Interrupted ], Keeper_owner_error.error) result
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
  -> ([ `Ran of 'a | `Busy of Keeper_turn_slot.autonomous_block ], Keeper_owner_error.error) result
(** Mailbox-linearized exclusive maintenance attempt. [defer_to_chat] fences
    background work behind queued/running chat and unavailable operation stores. *)

val begin_shutdown
  :  t
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (Keeper_turn_slot.begin_shutdown_result, Keeper_owner_error.error) result

val rollback_shutdown
  :  t
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (Keeper_turn_slot.rollback_shutdown_result, Keeper_owner_error.error) result

val restore_shutdown
  :  t
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (Keeper_turn_slot.restore_shutdown_result, Keeper_owner_error.error) result

val transition_shutdown
  :  t
  -> from_operation_id:Keeper_shutdown_types.Operation_id.t
  -> to_operation_id:Keeper_shutdown_types.Operation_id.t option
  -> (Keeper_turn_slot.transition_shutdown_result, Keeper_owner_error.error) result

val await_idle_after_shutdown : t -> (unit, Keeper_owner_error.error) result
(** Return after the Owner child that preceded the shutdown reservation has
    completed. The actor remains responsive while the caller waits. *)

val exact_projection
  :  t
  -> (Keeper_owner_reducer.projection, Keeper_owner_error.error) result
(** Mailbox-linearized projection for mutation and exact-operation paths. *)

val apply_meta
  :  t
  -> Keeper_owner_reducer.meta_command
  -> (Keeper_meta_contract.keeper_meta option, Keeper_owner_error.error) result

val create_from_input_birth : t -> Keeper_meta_contract.keeper_meta ->
  Keeper_input_birth.seed -> (Keeper_meta_contract.keeper_meta option, Keeper_owner_error.error) result
(** Empty-actor creation only. Validates the exact live creation seed, registers
    its retained input predecessor without changing the prior-history floor,
    then publishes metadata before allowing a child to start. A registration
    followed by metadata failure remains durable evidence, never success or
    dispatch. Uncertain store outcomes are returned without replay. *)

val read_operations
  :  t
  -> label:string
  -> (Keeper_chat_operation_store.t -> ('a, Keeper_chat_operation_store.error) result)
  -> ('a, Keeper_owner_error.error) result
(** Run a read of this Owner's store in its mailbox. [label] names it in the
    error of a read that raises. *)

val exact_operation
  :  t
  -> Chat_operation.Operation_id.t
  -> (Chat_operation.t option, Keeper_owner_error.error) result

(** {!Keeper_chat_operation_store.operations_beginning_with} on this Owner's
    store. [counted] must be pure: it runs inside the Owner's store call. *)
val operations_beginning_with
  :  t
  -> prefix:Chat_operation.Operation_id.t
  -> counted:(source:Yojson.Safe.t -> bool)
  -> (Keeper_chat_operation_store.id_prefix_match, Keeper_owner_error.error) result

(** Durable [Failed] records, including batch members and earlier starts, in
    the order of {!Keeper_chat_operation_store.list_failed}. The registry
    retries their idempotent journal and transcript projections; the owner has
    no transcript of its own. *)
val failed_operations_at_start : t -> Chat_operation.t list

val complete_restart_settlement :
  t ->
  prior_writers:prior_writers ->
  journal_terminal:(Keeper_chat_operation_settlement.restart_native_call ->
    (Agent_core.Agent.execution_terminal_disposition option, string) result) ->
  (Chat_operation.t list, Keeper_owner_error.error) result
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
val direct_checkpoint : t -> operation_id:Chat_operation.Operation_id.t -> (Keeper_semantic_execution.gate_checkpoint option, Keeper_owner_error.error) result

val direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> (Keeper_native_call.state, Keeper_owner_error.error) result

(** Who may still write the call [call_id]. Process memory only: a committed
    {!bind_direct_native_call} of the call makes it [Writer_unproven]. *)
val native_call_writer : t -> call_id:string -> (native_call_writer, Keeper_owner_error.error) result

type current_input_checkpoint =
  { trace_id : Keeper_id.Trace_id.t
  ; session_root : string
  ; observation : Keeper_chat_operation_store.input_checkpoint_observation }

val current_input_checkpoint : t -> (current_input_checkpoint, Keeper_owner_error.error) result
(** Capture this Owner's current trace, original workspace root and durable
    input relation in one mailbox read. This immutable observation is not
    response, continuation or filesystem mutation authority. Missing metadata
    and store failure remain errors; canonical files are not a fallback. *)

type history_clear_writer

val begin_history_clear : t -> (history_clear_writer, Keeper_owner_error.error) result
(** Capture a fresh clear authority in the current inherited Maintenance child,
    under the journal's sticky operation fence and full unsettled-state guard.
    Admission refuses stopping/shutdown. This alone performs no clear effect. *)

val history_clear_authority : history_clear_writer -> Keeper_history_clear.authority

val commit_history_clear : t -> writer:history_clear_writer ->
  receipt:Keeper_history_clear.receipt -> (unit, Keeper_owner_error.error) result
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
  (input_checkpoint_writer, Keeper_owner_error.error) result

val input_checkpoint_reference : input_checkpoint_writer -> Keeper_checkpoint_ref.t option
(** None means this trace has no recorded input observation. Some may name a
    payload with pending_input=None; consumed evidence is never unobserved. *)

val input_checkpoint : t -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_chat_operation_store.input_checkpoint_observation, Keeper_owner_error.error) result

val advance_autonomous_input_checkpoint : ?allow_turn_reset:bool -> t ->
  writer:input_checkpoint_writer ->
  checkpoint:Keeper_checkpoint_ref.t -> (input_checkpoint_writer, Keeper_owner_error.error) result

val advance_direct_input_checkpoint : ?allow_turn_reset:bool -> t ->
  writer:input_checkpoint_writer ->
  operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t -> checkpoint:Keeper_checkpoint_ref.t ->
  (input_checkpoint_writer, Keeper_owner_error.error) result
(** Revalidate current trace, original child token and lane in the mailbox,
    then compare the predecessor inside the journal transaction. Direct input
    and native checkpoint advance atomically. A cancelled child can still
    record its receipt while Owner stops; a new writer cannot be admitted.
    Stale witnesses refuse, uncertain commits remain Error, and callers must
    reconcile both durable relations before any further publication. *)

val bind_retired_input_cut : t -> writer:input_checkpoint_writer ->
  operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t ->
  cut:Keeper_input_history_cut.binding -> (input_checkpoint_writer, Keeper_owner_error.error) result
(** Admit a new call and the exact retired-response cut together. This requires
    the current direct child and refuses stopping/shutdown admission. *)

(** Admit a native call for dispatch: a fresh one, a replacement for a retired
    one, or the same call again when its scope resumes. A stopping Owner refuses
    it with [Owner_stopping]. Checkpoint and terminal receipts are still
    accepted while it stops. *)
val bind_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t -> (unit, Keeper_owner_error.error) result

val checkpoint_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t -> checkpoint:Keeper_checkpoint_ref.t -> (unit, Keeper_owner_error.error) result

val terminal_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> disposition:Agent_core.Agent.execution_terminal_disposition -> (unit, Keeper_owner_error.error) result

val go_on_from_direct_native_call : t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> call_id:string -> (unit, Keeper_owner_error.error) result
(** On disk before this returns: the operation goes on from this call's
    checkpoint in a new call ({!Keeper_native_call.Goes_on}). A stopping Owner
    records it too. *)

val begin_answer_send : t -> operation_id:Chat_operation.Operation_id.t -> turn_ref:string option ->
  (unit, Keeper_owner_error.error) result
(** On disk before this returns: the answer of this turn is about to leave for
    an outside channel. An error means that it must not be sent, because a send
    already began, the Owner is stopping, or the store did not take the record. *)

val confirm_answer_send : t -> operation_id:Chat_operation.Operation_id.t ->
  (unit, Keeper_owner_error.error) result
(** The channel took the whole answer. *)

val defer_direct_checkpoint : ?receipt_waits:Keeper_semantic_execution.receipt_obligation list -> t ->
  operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  checkpoint:Keeper_semantic_execution.gate_checkpoint -> (Chat_operation.t, Keeper_owner_error.error) result
(** [receipt_waits] ends the turn on background receipts: the requests join the
    execution's owner record in the same transaction (see
    {!Keeper_chat_checkpoint_wait.defer_direct_checkpoint}). *)

val receipt_arrived : t -> request_id:string ->
  resolution:Keeper_semantic_execution.receipt_resolution ->
  (Keeper_chat_receipts.receipt_resolution_outcome, Keeper_owner_error.error) result
(** Tells the Owner that the request's receipt is in the outbox, or that its
    source is gone. The Owner finds the execution that owns the request and
    starts a claim when its last pending receipt arrived. A repeated or late
    notice changes nothing. *)

val settle_lost_receipt : t -> request_id:string -> retain:(unit -> (unit, string) result) ->
  (Keeper_chat_receipts.receipt_resolution_outcome, Keeper_owner_error.error) result
(** Settles a wait whose receipt will not come. When the request's entry is
    still [Pending], the Owner runs [retain], which writes the receipt, and then
    resolves the entry as [Source_lost]; otherwise it writes nothing and answers
    [Receipt_already_arrived] or [Receipt_without_owner]. Both steps run in one
    Owner command, so a receipt that arrived and was read in the meantime is
    never answered by a second one. A failed [retain] is an [Error] that leaves
    the entry [Pending]. *)

type input_response_error =
  | Response_owner_error of Keeper_owner_error.error
  | Response_installation_error of Keeper_input_wait_response.installation_error
  | Response_intent_error of
      { prepared_intent : Keeper_semantic_execution.input_response_intent
      ; cause : Keeper_owner_error.error
      }
  | Response_commit_unconfirmed of
      { installed_checkpoint : Keeper_checkpoint_ref.t
      ; cause : Keeper_owner_error.error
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
  ([ `Accepted | `Busy of Keeper_turn_slot.autonomous_block ], input_response_error) result
(** Explicit response under an exclusive original Owner maintenance child. Busy
    means no response effects began. Acceptance consumes the exact wait/input
    witness and enables only the original operation continuation. Partial file
    installation or uncertain journal acknowledgement remains Error. *)

val direct_input_wait : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_wait option, Keeper_owner_error.error) result

val direct_input_restart : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, Keeper_owner_error.error) result

val defer_direct_input_wait : t -> operation_id:Chat_operation.Operation_id.t ->
  request:Agent_core.Agent_input_request.t ->
  (Chat_operation.t, Keeper_owner_error.error) result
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
  observed:Keeper_semantic_execution.gate_checkpoint -> (unit, Keeper_owner_error.error) result

val direct_runtime_retry : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.runtime_retry option, Keeper_owner_error.error) result

val defer_direct_runtime_retry : ?retry_wait:runtime_retry_wait -> t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> continuation:Keeper_semantic_execution.runtime_retry ->
  (Chat_operation.t, Keeper_owner_error.error) result
(** A cooling retry can advance the Owner's pending observation wake. A later
    retry does not postpone an earlier wake. This schedules observation only;
    the durable retry deadline and exact dependency witness still authorize
    eligibility. *)

val resume_direct_runtime_retry : t -> operation_id:Chat_operation.Operation_id.t ->
  observed:Keeper_semantic_execution.runtime_retry -> (unit, Keeper_owner_error.error) result

val defer_direct_input_restart : t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> restart:Keeper_semantic_execution.input_restart ->
  (Chat_operation.t, Keeper_owner_error.error) result
(** Queue a running operation whose turn stalled before it saved any tool
    result, to run again from its admitted input once the restart's earliest
    start has passed. The Owner re-offers it at that time, also after a
    restart of the process. *)

val begin_direct_input_restart : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, Keeper_owner_error.error) result
(** For a claimed operation: [Some restart] when it was queued by
    {!defer_direct_input_restart}, now running again; [None] otherwise. *)

val pause_and_interrupt : ?expected_control_token:string -> t -> Keeper_turn_slot.interrupt_target -> (Keeper_turn_slot.pause_result * string, Keeper_owner_error.error) result

val interrupt_turn : ?expected_control_token:string -> t -> Keeper_turn_slot.interrupt_target -> (Keeper_turn_slot.pause_result * string, Keeper_owner_error.error) result
(** Stop an exact current execution or invalidate a pending admission without
    pausing the Keeper. Admission remains open for queued and future operations
    unless explicitly paused by an operator latch. *)

val chat_control_token : t -> string

val submit_interactive_operation : t -> operation_id:Chat_operation.Operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t -> intent:Keeper_turn_slot.interactive_intent -> (Keeper_operation_inventory.operation_acceptance * Keeper_turn_slot.interactive_receipt, Keeper_owner_error.error) result
(** Admit in durable FIFO queue order, then apply the supplied exact control
    intent within the same mailbox command. Interactive admission itself does
    not reorder queued work; explicit queue-priority operations can do so.
    Replayed admissions and stale control tokens perform no control effects.
    An applied intent whose [target] interrupted the running turn
    ([interrupt] is [Some Operation_interrupt_signalled]) also gives the chat
    line the next turn the two lines contend for (see {!turn_in_flight}). *)

val run_next_operation : ?priority_predecessors:Chat_operation.Operation_id.t list ->
  t -> operation_id:Chat_operation.Operation_id.t ->
  observed:Keeper_turn_slot.interrupt_target option -> (Keeper_turn_slot.run_next_result, Keeper_owner_error.error) result
(** Prioritize a queued operation. [priority_predecessors] keeps automatic
    priority after the latest still-queued earlier request. Omission retains
    explicit run-next's absolute-front behavior. An operator pause can refuse
    the request; invalid or unavailable queued operations return an error.
    An applied run-next gives the chat line the next turn the two lines
    contend for, ahead of a parked {!run_autonomous_turn} offer (see
    {!turn_in_flight}). *)

val submit_connector_operation :
  t -> operation_id:Chat_operation.Operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t ->
  offer:Keeper_fork_admission.offer option -> (Keeper_operation_inventory.connector_acceptance, Keeper_owner_error.error) result

val submit_operation
  :  t
  -> operation_id:Chat_operation.Operation_id.t
  -> source:Yojson.Safe.t
  -> input:Yojson.Safe.t
  -> (Keeper_operation_inventory.operation_acceptance, Keeper_owner_error.error) result

val list_queued_operations
  :  t
  -> after_sequence:int64 option
  -> limit:int
  -> (Chat_operation.t list, Keeper_owner_error.error) result

val edit_queued_operation
  :  t
  -> operation_id:Chat_operation.Operation_id.t
  -> input:Yojson.Safe.t
  -> (Chat_operation.t, Keeper_owner_error.error) result

val move_queued_operation_to_end
  :  t
  -> Chat_operation.Operation_id.t
  -> (Chat_operation.t, Keeper_owner_error.error) result

val cancel_queued_operation
  :  t
  -> Chat_operation.Operation_id.t
  -> (Chat_operation.t, Keeper_owner_error.error) result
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
  -> (pending_stop, Keeper_owner_error.error) result
(** Select queued and running executions in one mailbox step. [matches] must
    accept every source of a shared execution. [authorize] runs immediately
    before each effect, including a cancellation after child teardown. Loss
    of authority ends the walk, uncertainty returns [Stop_unconfirmed].
    Both callbacks must tolerate a store worker and never re-enter the Owner.
    The admission lock covers this step, including any interrupt. *)

val await_operation_stop : pending_stop -> (operation_stop, Keeper_owner_error.error) result
(** Wait outside the admission lock. A publishing child may have requeued
    its execution, including during interruption. The Owner settles that
    cancellation before starting another child, even if the caller leaves. *)

val batch_operations : t -> Chat_operation.Operation_id.t -> (Chat_operation.t list, Keeper_owner_error.error) result

val undelivered_replies : t -> (Chat_operation.t list, Keeper_owner_error.error) result
(** {!Keeper_chat_operation_store.undelivered_replies}. *)

val claim_next_operation : t -> (Chat_operation.t option, Keeper_owner_error.error) result
(** Manual claim on a free Owner. When a child holds the slot only that
    chat executor's [claim] callback can take the next operation. *)

val succeed_running_operation
  :  t
  -> operation_id:Chat_operation.Operation_id.t
  -> outcome_ref:string
  -> (Chat_operation.t, Keeper_owner_error.error) result

val begin_stopping : t -> (unit, Keeper_owner_error.error) result
(** Reject new mutation and submit commands, cancel an active child turn, and
    return only after its terminal operation transition has been attempted. *)

module For_testing : sig
  val commit_metadata_transition :
    base_path:string -> keeper_name:string -> Keeper_meta_commit.store -> Keeper_owner_reducer.transition ->
    (Keeper_owner_reducer.state, Keeper_owner_error.error) result
  (** Exercise the Owner's persistence exception boundary without a mailbox. *)

  val mailbox_depth : t -> int

  (** The race {!request} runs to hand a command to the mailbox: [`Enqueued]
      once the mailbox has taken it, even when [closed] resolved in the same
      scheduler pass; [`Closed] only when it had not. *)
  val enqueue_unless_closed :
    'a Eio.Stream.t -> 'a -> closed:unit Eio.Promise.t -> [ `Enqueued | `Closed ]
end

val direct_gate_state : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_wait_state option, Keeper_owner_error.error) result

val direct_gate_obligations : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_obligation list, Keeper_owner_error.error) result

val direct_gate_told : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_obligation option, Keeper_owner_error.error) result

val defer_direct_gate : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  waiting:Keeper_semantic_execution.gate_wait -> (Chat_operation.t, Keeper_owner_error.error) result

val resolve_direct_gate : t -> operation_id:Chat_operation.Operation_id.t ->
  resolution:Keeper_semantic_execution.gate_resolution -> (Chat_operation.t, Keeper_owner_error.error) result

val resume_direct_gate : t -> operation_id:Chat_operation.Operation_id.t ->
  waiting:Keeper_semantic_execution.gate_wait -> resolution:Keeper_semantic_execution.gate_resolution -> (unit, Keeper_owner_error.error) result

val direct_gate_waits : t -> ((Chat_operation.Operation_id.t * Keeper_semantic_execution.gate_wait_state) list, Keeper_owner_error.error) result

val discharge_direct_gate : t -> operation_id:Chat_operation.Operation_id.t ->
  obligation:Keeper_semantic_execution.gate_obligation -> (unit, Keeper_owner_error.error) result

val defer_direct_gate_reconciliation : t -> operation_id:Chat_operation.Operation_id.t -> execution_digest:string ->
  binding:Keeper_semantic_execution.gate_binding -> diagnostic:string -> (Chat_operation.t, Keeper_owner_error.error) result

val direct_gate_binding : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_binding option, Keeper_owner_error.error) result

val direct_gate_bindings : t -> ((Chat_operation.Operation_id.t * Keeper_semantic_execution.gate_binding) list, Keeper_owner_error.error) result

val reconcile_direct_gate_binding : t -> operation_id:Chat_operation.Operation_id.t ->
  binding:Keeper_semantic_execution.gate_binding -> waiting:Keeper_semantic_execution.gate_wait -> (unit, Keeper_owner_error.error) result

val direct_preparation_wait : t -> operation_id:Chat_operation.Operation_id.t ->
  (Keeper_chat_preparation_wait.preparation_wait_observation option,Keeper_owner_error.error) result

val wait_direct_preparation : t -> operation_id:Chat_operation.Operation_id.t ->
  execution_digest:string -> observed:Keeper_semantic_execution.gate_checkpoint ->
  failure:Agent_core.Error.t -> (Chat_operation.t,Keeper_owner_error.error) result
(** Requires the inherited exact executing child and a positive typed guidance
    preparation failure. No generic Config/transport failure grants this action. *)

(** [Store_unavailable] can leave an explicitly authorized retry committed.
    Storage recovery may admit that same operation; reread its state and
    preparation wait before issuing another revision-checked retry. *)
val retry_direct_preparation : t -> operation_id:Chat_operation.Operation_id.t ->
  expected_revision:int64 -> execution_digest:string -> (Chat_operation.t,Keeper_owner_error.error) result

val enter_direct_preparation : t -> operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string -> (unit,Keeper_owner_error.error) result
