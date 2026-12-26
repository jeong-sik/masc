(** Process-local inventory of per-Keeper owners.

    The existing BasePath process lease remains the authority.  This module
    adds no process lease, worker epoch, or persistent ownership record. *)

type install_error =
  | Inventory_already_installed of string
  | Inventory_load_failed of
      { keeper_name : string option
      ; detail : string
      }

type lookup_error =
  | Inventory_not_installed of string
  | Owner_not_found of string
  | Owner_unavailable of string
  | Owner_initialization_failed of Keeper_owner_error.error
  | Own_process_refused of
      { keeper_name : string
      ; detail : string
      }
      (** The Keeper runs in a process of its own ({!Keeper_own_process}), and
          the command does not reach it or found no Owner there. *)
  | Inventory_stopping

type command_error =
  | Command_lookup_failed of lookup_error
  | Command_lifecycle_reserved of Keeper_lifecycle_reservation.snapshot
  | Command_rejected of Keeper_owner_error.error

exception Install_failed of install_error

val install_from_store
  :  sw:Eio.Switch.t
  -> operation_runner:Keeper_operation_runner.operation_runner option
  -> Workspace.config
  -> (int, install_error) result
(** Load each valid persisted Keeper independently and start exactly one owner
    actor for it under [sw]. A snapshot the store reads as absent (the file is
    gone, or it does not decode under the current schema, which the store
    reports at WARN) is not in the inventory: the name stays unknown to the
    pool and [create_meta] materialises it, at boot from its TOML declaration.
    A snapshot the store cannot read at all, or whose payload identity differs
    from its path, is reported and fenced under its exact Keeper name without
    preventing other owners from starting; that name cannot be read, created,
    or mutated until process restart re-audits durable state. Failure to
    enumerate the inventory still fails installation. Returns the installed
    owner count.

    The caller holds the base path lease
    ([Server_startup_takeover.acquire_base_path_lock]), which admits a process
    only after the previous holder exited. The first pool installed for a base
    path in this process therefore settles restarts with
    [Keeper_owner.Prior_writers_exited]; any later one in this process, with
    [Prior_writers_unproven]. *)

val install_one_from_store
  :  sw:Eio.Switch.t
  -> operation_runner:Keeper_operation_runner.operation_runner option
  -> keeper_name:string
  -> Workspace.config
  -> (int, install_error) result
(** {!install_from_store} for the process of one Keeper. No other Keeper's
    files are read. The caller holds that Keeper's lease
    ([Keeper_process_lease]), which admits a process only after the previous
    holder exited. *)

val get
  :  base_path:string
  -> keeper_name:string
  -> (Keeper_owner.t, lookup_error) result
(** The Owner in this process. *)

(** What a routine reader asks of an Owner, wherever it runs. *)
type observation =
  { stopping : bool
  ; meta : Keeper_meta_contract.keeper_meta option
  ; operations : Keeper_operation_inventory.operation_projection
  ; chat_control_token : string
  ; meta_write_unsettled : bool
  ; turn_in_flight : Keeper_turn_slot.turn_in_flight option
  ; shutdown_operation_id : Keeper_shutdown_types.Operation_id.t option
  }

val observe
  :  base_path:string
  -> keeper_name:string
  -> (observation, lookup_error) result
(** Lock-free. A Keeper's own process that has said nothing yet is an error. *)

val observed_busy : observation -> bool
(** {!Keeper_owner.busy}. *)

val hand_over
  :  base_path:string
  -> keeper_name:string
  -> Keeper_own_process.t
  -> (unit, lookup_error) result
(** Send this Keeper's commands to its process from now on, and return once the
    Owner here has stopped and closed its files. The process starts after it.
    A Keeper whose process a server before this one started has no Owner here. *)

val open_here : base_path:string -> keeper_name:string -> (unit, string) result
(** Start the Owner of a Keeper whose process, of a server before this one, was
    seen to end. *)

val take_back
  :  base_path:string
  -> keeper_name:string
  -> Keeper_own_process.t
  -> (unit, string) result
(** Start the Owner here again. The caller has seen the process end. A Keeper
    without a meta has no Owner. *)

val clear_unavailable
  :  base_path:string
  -> keeper_name:string
  -> (bool, lookup_error) result
(** Clear a fenced [unavailable] entry for [keeper_name] so explicit recovery,
    recreation, or restart can reinstall the owner without restarting the
    process. Returns [Ok true] when an unavailable fence was removed and
    [Ok false] when [keeper_name] was not fenced. *)

val complete_restart_settlements :
  base_path:string ->
  journal_terminal:(keeper_name:string -> session_root:string ->
    Keeper_chat_operation_settlement.restart_native_call ->
    (Agent_core.Agent.execution_terminal_disposition option, string) result) ->
  (int, install_error) result
(** Retain the canonical reader for this BasePath pool's lifetime and snapshot
    installed handles in the same registry critical section. Complete their
    startup settlement without holding owners_mu; Owners registered afterwards
    use that same reader before creation returns. Owners registered earlier
    belong to the snapshot even if their metadata is still being created.
    Call after application runtime initialization and before persistence
    claim/start, also for standalone compositions. Individual failures close
    and fence only that exact Owner as unavailable. Returns the count of
    snapshot owners whose completion succeeded. No process-global reader is
    installed. *)

val operation_projection
  :  base_path:string
  -> keeper_name:string
  -> (Keeper_operation_inventory.operation_projection, lookup_error) result
(** Lock-free immutable operation inventory for routine read models. *)

val wake_operation_drain
  :  base_path:string
  -> keeper_name:string
  -> (unit, command_error) result
(** Notify one Owner that its operation runner dependency is ready. *)

val run_autonomous_turn
  :  base_path:string
  -> keeper_name:string
  -> (unit -> 'a)
  -> ([ `Ran of 'a | `Busy of Keeper_turn_slot.autonomous_block | `Interrupted ], command_error) result
(** Request one autonomous turn from the Keeper's Owner
    ({!Keeper_owner.run_autonomous_turn}). *)

val run_maintenance_if_idle
  :  ?defer_to_chat:bool
  -> base_path:string
  -> keeper_name:string
  -> (unit -> 'a)
  -> ([ `Ran of 'a | `Busy of Keeper_turn_slot.autonomous_block ], command_error) result
(** Submit one exclusive maintenance attempt to the Keeper's Owner mailbox.
    [defer_to_chat] reserves priority for queued/running chat; default false
    preserves explicit maintenance transactions. *)

val shutdown_operation_id
  :  base_path:string
  -> keeper_name:string
  -> (Keeper_shutdown_types.Operation_id.t option, lookup_error) result

val begin_shutdown
  :  base_path:string
  -> keeper_name:string
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (Keeper_turn_slot.begin_shutdown_result, command_error) result

val rollback_shutdown
  :  base_path:string
  -> keeper_name:string
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (Keeper_turn_slot.rollback_shutdown_result, command_error) result

val restore_shutdown
  :  base_path:string
  -> keeper_name:string
  -> operation_id:Keeper_shutdown_types.Operation_id.t
  -> (Keeper_turn_slot.restore_shutdown_result, command_error) result

val transition_shutdown
  :  base_path:string
  -> keeper_name:string
  -> from_operation_id:Keeper_shutdown_types.Operation_id.t
  -> to_operation_id:Keeper_shutdown_types.Operation_id.t option
  -> (Keeper_turn_slot.transition_shutdown_result, command_error) result
(** Hand admission from [from_operation_id] to [to_operation_id] in both the
    Owner and the intake fence. [Shutdown_transition_reserved_by_other] means
    both records name that other operation. When the two disagree, or the
    Owner refuses, the answer is [Error] and each record keeps what it held
    before the call, unless another fence writer moved the fence meanwhile;
    the error then names its new value. *)

val await_idle_after_shutdown
  :  base_path:string
  -> keeper_name:string
  -> (unit, command_error) result
(** Join the Owner child and durable intake that preceded its shutdown
    reservation. *)

val apply_meta
  :  ?lifecycle_token:Keeper_lifecycle_reservation.token
  -> base_path:string
  -> keeper_name:string
  -> Keeper_owner_reducer.meta_command
  -> (Keeper_meta_contract.keeper_meta option, command_error) result
(** Mailbox-linearized metadata mutation.  Registry metadata is refreshed only
    from the committed owner projection.  The existing lifecycle reservation
    remains the admission authority through the owner commit. *)

val apply_meta_for_base_path
  :  base_path:Keeper_registry_types.Registry_base_path.t
  -> keeper_name:string
  -> Keeper_owner_reducer.meta_command
  -> (Keeper_meta_contract.keeper_meta option, command_error) result

val allocate_turn
  :  base_path:string
  -> keeper_name:string
  -> (int, command_error) result
(** Hand out the Keeper's next turn number. The Owner advances the durable
    [runtime.last_turn_id] and persists it before this returns, so a turn
    writes nothing under its number until the number is spent. Every turn
    path takes its number here and nowhere else (#52839). *)

val commit_turn_runtime
  :  base_path:string
  -> keeper_name:string
  -> before:Keeper_meta_contract.keeper_meta
  -> after:Keeper_meta_contract.keeper_meta
  -> (Keeper_meta_contract.keeper_meta option, command_error) result
(** Derive and commit only the closed turn delta. Cumulative fields are added
    to the actor's current snapshot; callers cannot overwrite the record. *)

val create_meta
  :  ?intake_token:Keeper_shutdown_intake_fence.intake_token
  -> ?initial_input:Keeper_input_birth.seed
  -> base_path:string
  -> Keeper_meta_contract.keeper_meta
  -> (Keeper_meta_contract.keeper_meta option, command_error) result
(** Under the durable-intake fence, install an empty actor for a new Keeper,
    then commit its first snapshot via the closed [Create] command. A failed
    commit leaves the empty actor in place so same-name retries remain
    mailbox-linearized. An active shutdown reservation rejects creation before
    an empty actor is installed. When [intake_token] is supplied, the caller's
    already-open exact-name intake transaction is reused instead of reacquiring
    the same fence. [initial_input] uses the Owner's creation-only command;
    ordinary metadata creation never infers a new-trace input authority. Once
    the pool has its canonical restart reader, finish the new actor's retained
    startup calls before committing metadata or a new input birth. A failed
    completion returns the unavailable exact Owner instead of creation success. *)

val batch_operations : base_path:string -> keeper_name:string ->
  Keeper_chat_operation.Operation_id.t ->
  (Keeper_chat_operation.t list, command_error) result

val undelivered_replies : base_path:string -> keeper_name:string ->
  (Keeper_chat_operation.t list, command_error) result
(** {!Keeper_chat_operation_store.undelivered_replies}. *)

val exact_operation
  :  base_path:string
  -> keeper_name:string
  -> Keeper_chat_operation.Operation_id.t
  -> (Keeper_chat_operation.t option, command_error) result

(** {!exact_operation} for the child that runs the operation. Like
    {!direct_native_call} it still reaches an installed Owner after
    [begin_stopping_all] has fenced the inventory. *)
val operation_of_draining_child
  :  base_path:string
  -> keeper_name:string
  -> Keeper_chat_operation.Operation_id.t
  -> (Keeper_chat_operation.t option, command_error) result

(** {!Keeper_owner.operations_beginning_with} on the exact Keeper's Owner. *)
val operations_beginning_with
  :  base_path:string
  -> keeper_name:string
  -> prefix:Keeper_chat_operation.Operation_id.t
  -> counted:(source:Yojson.Safe.t -> bool)
  -> (Keeper_chat_operation_store.id_prefix_match, command_error) result

(** Durable cooperative checkpoint continuation, independent of provider retry. *)
val direct_checkpoint : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> (Keeper_semantic_execution.gate_checkpoint option, command_error) result

(** [direct_native_call], [checkpoint_direct_native_call] and
    [terminal_direct_native_call] still reach an installed Owner after
    [begin_stopping_all] has fenced the inventory, so the child that Owner is
    draining records its native call receipt. [bind_direct_native_call] admits
    a call for dispatch, a fresh one or a resumed one. It is refused with
    [Inventory_stopping] once the fence is up, and a stopping Owner refuses it
    with [Owner_stopping]. *)
val direct_native_call : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_native_call.state, command_error) result
(** {!Keeper_owner.native_call_writer} of the installed Owner. *)
val native_call_writer : base_path:string -> keeper_name:string -> call_id:string ->
  (Keeper_owner.native_call_writer, command_error) result
val current_input_checkpoint : base_path:string -> keeper_name:string ->
  (Keeper_owner.current_input_checkpoint, command_error) result
(** Read the original Owner's current trace/root/input tuple, including while
    draining. This lookup does not create an Owner or grant response admission. *)
val begin_history_clear : base_path:string -> keeper_name:string ->
  (Keeper_owner.history_clear_writer, command_error) result
val commit_history_clear : base_path:string -> keeper_name:string ->
  writer:Keeper_owner.history_clear_writer -> receipt:Keeper_history_clear.receipt ->
  (unit, command_error) result
(** Fresh admission uses the normal lifecycle fence; an already installed clear
    receipt reaches its original draining Owner through the receipt lookup. *)
val begin_input_checkpoint : base_path:string -> keeper_name:string -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_owner.input_checkpoint_writer, command_error) result
val input_checkpoint : base_path:string -> keeper_name:string -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_chat_operation_store.input_checkpoint_observation, command_error) result
val advance_autonomous_input_checkpoint : allow_turn_reset:bool -> base_path:string -> keeper_name:string ->
  writer:Keeper_owner.input_checkpoint_writer -> checkpoint:Keeper_checkpoint_ref.t ->
  (Keeper_owner.input_checkpoint_writer, command_error) result
val advance_direct_input_checkpoint : allow_turn_reset:bool -> base_path:string -> keeper_name:string ->
  writer:Keeper_owner.input_checkpoint_writer -> operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string -> call_id:string -> observed:Keeper_checkpoint_ref.t ->
  checkpoint:Keeper_checkpoint_ref.t -> (Keeper_owner.input_checkpoint_writer, command_error) result
(** Writer capture uses admission lookup; durable reads and publication reach
    an existing stopping Owner so its draining child can record actual input. *)
val bind_retired_input_cut : base_path:string -> keeper_name:string -> writer:Keeper_owner.input_checkpoint_writer ->
  operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t ->
  cut:Keeper_input_history_cut.binding -> (Keeper_owner.input_checkpoint_writer, command_error) result
(** Admit a new call and the exact retired-response cut together. This requires
    the current direct child and refuses stopping/shutdown admission. *)
val bind_direct_native_call : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t -> (unit, command_error) result
val checkpoint_direct_native_call : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t -> checkpoint:Keeper_checkpoint_ref.t -> (unit, command_error) result
val terminal_direct_native_call : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> disposition:Agent_core.Agent.execution_terminal_disposition -> (unit, command_error) result
val go_on_from_direct_native_call : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> (unit, command_error) result
(** {!Keeper_owner.go_on_from_direct_native_call}. *)
val begin_answer_send : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> turn_ref:string option -> (unit, command_error) result
(** {!Keeper_owner.begin_answer_send}. Refused with [Inventory_stopping] once
    [begin_stopping_all] has fenced the inventory. *)
val confirm_answer_send : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> (unit, command_error) result
(** {!Keeper_owner.confirm_answer_send}. It still reaches a stopping Owner. *)
val defer_direct_checkpoint : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  checkpoint:Keeper_semantic_execution.gate_checkpoint ->
  receipt_waits:Keeper_semantic_execution.receipt_obligation list -> (Keeper_owner.Chat_operation.t, command_error) result
val receipt_arrived : base_path:string -> keeper_name:string -> request_id:string ->
  resolution:Keeper_semantic_execution.receipt_resolution ->
  (Keeper_chat_receipts.receipt_resolution_outcome, command_error) result
val settle_lost_receipt : base_path:string -> keeper_name:string -> request_id:string ->
  retain:(unit -> (unit, string) result) ->
  (Keeper_chat_receipts.receipt_resolution_outcome, command_error) result
(** See {!Keeper_owner.settle_lost_receipt}. *)
type input_response_error =
  | Response_owner_lookup_failed of lookup_error
  | Response_owner_failed of Keeper_owner.input_response_error
val input_response_error_to_string : input_response_error -> string
(** Lookup and Owner response failure remain distinct; installation/commit
    uncertainty is never folded into a generic command rejection. *)
val respond_direct_input_wait : base_path:string -> keeper_name:string -> net:Eio_context.eio_net ->
  operation_id:Keeper_chat_operation.Operation_id.t -> observed:Keeper_semantic_execution.input_wait ->
  response:Agent_core.Hooks.elicitation_response ->
  ([ `Accepted | `Busy of Keeper_turn_slot.autonomous_block ], input_response_error) result
(** Explicit response under an exclusive original Owner maintenance child. Busy
    means no response effects began. Acceptance consumes the exact wait/input
    witness and enables only the original operation continuation. Partial file
    installation or uncertain journal acknowledgement remains Error. *)
val direct_input_wait : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_wait option, command_error) result
val direct_input_restart : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, command_error) result
val defer_direct_input_wait : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  request:Agent_core.Agent_input_request.t ->
  (Keeper_chat_operation.t, command_error) result
(** Existing-Owner receipt lookup. Deferral still requires the original live
    chat child and verifies the visible request before publishing a wait;
    neither lookup nor a pending question grants dispatch rights. *)
val resume_direct_checkpoint : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  observed:Keeper_semantic_execution.gate_checkpoint -> (unit, command_error) result

val direct_runtime_retry : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.runtime_retry option, command_error) result
val defer_direct_runtime_retry : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  continuation:Keeper_semantic_execution.runtime_retry -> retry_wait:Keeper_owner.runtime_retry_wait option ->
  (Keeper_chat_operation.t, command_error) result
val resume_direct_runtime_retry : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> observed:Keeper_semantic_execution.runtime_retry ->
  (unit, command_error) result
val defer_direct_input_restart : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  restart:Keeper_semantic_execution.input_restart -> (Keeper_chat_operation.t, command_error) result
val begin_direct_input_restart : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, command_error) result

val pause_observed_turn : base_path:string -> keeper_name:string ->
  interrupt_token:Keeper_interrupt_token.t ->
  (Keeper_turn_slot.pause_result * string, command_error) result
val pause_running_operation : ?expected_control_token:string -> base_path:string -> keeper_name:string ->
  Keeper_chat_operation.Operation_id.t -> (Keeper_turn_slot.pause_result * string, command_error) result

val stop_matching_operations
  :  base_path:string
  -> keeper_name:string
  -> matches:(Yojson.Safe.t -> bool)
  -> authorize:(unit -> (bool, string) result)
  -> (Keeper_owner.operation_stop, command_error) result
(** See {!Keeper_owner.begin_operation_stop}. The lifecycle lock covers
    admission and interrupt, and is released before waiting for teardown. *)

val run_next_operation : ?priority_predecessors:Keeper_chat_operation.Operation_id.t list ->
  base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  interrupt_token:Keeper_interrupt_token.t option ->
  unit ->
  (Keeper_turn_slot.run_next_result, command_error) result

type interactive_target =
  | Observed_turn_token of Keeper_interrupt_token.t
  | Direct_operation_id of Keeper_owner.Chat_operation.Operation_id.t
val submit_interactive_operation : base_path:string -> keeper_name:string -> operation_id:Keeper_owner.Chat_operation.Operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t -> control_token:string -> target:interactive_target option -> (Keeper_operation_inventory.operation_acceptance * Keeper_turn_slot.interactive_receipt, command_error) result

val submit_connector_operation :
  base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  source:Yojson.Safe.t -> input:Yojson.Safe.t -> offer:Keeper_fork_admission.offer option ->
  (Keeper_operation_inventory.connector_acceptance, command_error) result

val submit_operation
  :  base_path:string
  -> keeper_name:string
  -> operation_id:Keeper_chat_operation.Operation_id.t
  -> source:Yojson.Safe.t
  -> input:Yojson.Safe.t
  -> (Keeper_operation_inventory.operation_acceptance, command_error) result

val list_queued_operations
  :  base_path:string
  -> keeper_name:string
  -> after_sequence:int64 option
  -> limit:int
  -> (Keeper_chat_operation.t list, command_error) result

val edit_queued_operation
  :  base_path:string
  -> keeper_name:string
  -> operation_id:Keeper_chat_operation.Operation_id.t
  -> input:Yojson.Safe.t
  -> (Keeper_chat_operation.t, command_error) result

val move_queued_operation_to_end
  :  base_path:string
  -> keeper_name:string
  -> Keeper_chat_operation.Operation_id.t
  -> (Keeper_chat_operation.t, command_error) result

val cancel_queued_operation
  :  base_path:string
  -> keeper_name:string
  -> Keeper_chat_operation.Operation_id.t
  -> (Keeper_chat_operation.t, command_error) result

val committed_meta
  :  base_path:string
  -> keeper_name:string
  -> (Keeper_meta_contract.keeper_meta option, command_error) result
(** The Keeper's meta after every write its Owner has done, wherever it runs. *)

val all_projections
  :  base_path:string
  -> (Keeper_owner_reducer.projection list, lookup_error) result
(** Lock-free fleet projection of the Owners in this process. *)

val turns_in_flight : base_path:string -> Keeper_turn_slot.turn_in_flight list option
(** The turn each installed Owner runs now, one entry per running turn, read
    from each Owner's published slot without waiting on the Owner. A stopping
    inventory is still read. [None] when no inventory is installed for
    [base_path]. *)

val begin_stopping_all
  :  base_path:string
  -> ((unit, Keeper_owner_error.error) result list, lookup_error) result
(** Fence the BasePath inventory, concurrently stop every Owner, and return
    after each active child has joined its terminal persistence attempt. The
    fence refuses every lookup except the native call receipt commands above. *)

val join_stop_under_way : base_path:string -> unit
(** For a fiber of an Owner's running child, before it records or tells that
    its turn failed. Returns at once while the inventory is not stopping. After
    {!begin_stopping_all} raised the fence it waits for the cancellation that
    stop sends to every running child, and raises it: the Owner then decides
    whether the operation waits for the next process or ends as interrupted.
    A failure of the turn's own that comes in that moment ends the same way. *)

val earlier_message_waits
  :  base_path:string
  -> Keeper_fork_store.row
  -> Keeper_fork_dialogue.address
  -> (bool, string) result
(** Whether an earlier message of this Slack thread or Discord channel went
    back from its fork to the Keeper's queue and still waits there. A
    blocking read-only read, for a channel fork that must not answer first. *)

val install_error_to_string : install_error -> string
val lookup_error_to_string : lookup_error -> string
val command_error_to_string : command_error -> string

module For_testing : sig
  val installed_owner_count : base_path:string -> int

  val quarantine_faulted_owner :
    base_path:string -> keeper_name:string -> Keeper_owner.t -> exn -> unit

  val ensure_in_pool :
    base_path:string ->
    Keeper_meta_contract.keeper_meta ->
    (Keeper_owner.t, lookup_error) result

  val with_record_failed_operations_hook :
    (keeper_name:string -> Keeper_owner.t -> unit) ->
    (unit -> 'a) ->
    'a
end

val heap_root : (Obj.t -> 'a) -> 'a
(** Run [walk] on this module's retained state, under the lock that guards
    it, for [Heap_roots.measure] to size with [Obj.reachable_words].
    Diagnostics only: the walk stalls the process for its duration. *)

val direct_gate_state : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_wait_state option, command_error) result
val direct_gate_waits : base_path:string -> keeper_name:string ->
  ((Keeper_chat_operation.Operation_id.t * Keeper_semantic_execution.gate_wait_state) list, command_error) result
val direct_gate_obligations : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_obligation list, command_error) result
val direct_gate_told : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_obligation option, command_error) result
(** {!Keeper_chat_gate_wait.direct_gate_told}. *)
val defer_direct_gate : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string -> waiting:Keeper_semantic_execution.gate_wait -> (Keeper_chat_operation.t, command_error) result
val resolve_direct_gate : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  resolution:Keeper_semantic_execution.gate_resolution -> (Keeper_chat_operation.t, command_error) result
val resume_direct_gate : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  waiting:Keeper_semantic_execution.gate_wait -> resolution:Keeper_semantic_execution.gate_resolution -> (unit, command_error) result
val discharge_direct_gate : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  obligation:Keeper_semantic_execution.gate_obligation -> (unit, command_error) result

val defer_direct_gate_reconciliation : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  binding:Keeper_semantic_execution.gate_binding -> diagnostic:string -> (Keeper_chat_operation.t, command_error) result

val direct_gate_binding : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_semantic_execution.gate_binding option, command_error) result

val direct_gate_bindings : base_path:string -> keeper_name:string ->
  ((Keeper_chat_operation.Operation_id.t * Keeper_semantic_execution.gate_binding) list, command_error) result
val reconcile_direct_gate_binding : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  binding:Keeper_semantic_execution.gate_binding -> waiting:Keeper_semantic_execution.gate_wait -> (unit, command_error) result

val direct_preparation_wait : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (Keeper_chat_preparation_wait.preparation_wait_observation option,command_error) result
val wait_direct_preparation : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_semantic_execution.gate_checkpoint -> failure:Agent_core.Error.t ->
  (Keeper_owner.Chat_operation.t,command_error) result
val retry_direct_preparation : base_path:string -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> expected_revision:int64 -> execution_digest:string ->
  (Keeper_owner.Chat_operation.t,command_error) result

val enter_direct_preparation : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string -> (unit,command_error) result
