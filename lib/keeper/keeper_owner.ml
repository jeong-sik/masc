let mailbox_capacity = 128

type cooling_retry_wake =
  { at : float
  ; superseded : unit Eio.Promise.t
  ; supersede : unit Eio.Promise.u
  }

let state_change_observer : (unit -> unit) Atomic.t = Atomic.make ignore
let install_state_change_observer observer = Atomic.set state_change_observer observer

let notify_state_change_observer ~keeper_name =
  let report exn =
    Log.Keeper.warn
      "keeper Owner state-change observer failed keeper=%s: %s"
      keeper_name
      (Printexc.to_string exn)
  in
  match (Atomic.get state_change_observer) () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (* The callback is non-yielding and runs on the Owner fiber. Preserve a
       real scope cancellation, but a callback that raises its own Cancelled
       must not turn an already committed command into Owner_closed. *)
    Eio.Fiber.check ();
    report exn
  | exception exn -> report exn
;;

type store =
  { replace : Keeper_meta_contract.keeper_meta -> (unit, string) result
  ; remove : Keeper_meta_contract.keeper_meta -> (unit, string) result
  }

module Chat_operation = Keeper_chat_operation
module Chat_operation_store = Keeper_chat_operation_store
module Operation_id = Chat_operation.Operation_id

type runtime_retry_revalidation =
  | Keep_retry_wait
  | Update_retry_wait of
      { replacement : Keeper_semantic_execution.runtime_retry
      ; next_wait : runtime_retry_wait
      }
and runtime_retry_wait = now:float -> observed:Keeper_semantic_execution.runtime_retry ->
  (runtime_retry_revalidation, string) result

type retry_witness =
  { retry : Keeper_semantic_execution.runtime_retry
  ; revalidate : runtime_retry_wait
  }

type operation_projection =
  { queued_count : int
  ; oldest_queued_created_at : float option
  ; has_claimable_queued : bool
  ; channel_observation_due : bool
  ; next_runtime_retry_wake : float option
  ; running_operation_id : Operation_id.t option
  ; terminal_count : int
  ; interrupted_count : int
  ; store_unavailable : bool
  }

type operation_interrupt_result =
  | Operation_interrupt_signalled
  | Operation_not_current of
      { running_operation_id : Operation_id.t option }
  | Operation_settling
  | Operation_maintenance_running
  | Operation_slot_held_by_autonomous_turn
  | Operation_interrupt_failed of string

type pause_result = Interrupt_result of operation_interrupt_result | Pending_admission_paused

type interrupt_target =
  | Observed_turn of { interrupt_token : Keeper_interrupt_token.t }
  | Direct_operation of Chat_operation.Operation_id.t

type run_next_result =
  | Run_next_paused
  | Run_next_applied of { signalled : bool; interrupt_error : string option }

type interactive_outcome = Applied | Stale_control | Paused | Replayed
type interactive_receipt =
  { outcome : interactive_outcome; chat_control_token : string
  ; interrupt : operation_interrupt_result option; resumed : bool }
type interactive_intent = { control_token : string; target : interrupt_target option }

type turn_lane =
  | Autonomous
  | Chat_operation
  | Maintenance

type turn_in_flight =
  { lane : turn_lane
  ; started_at : float
  ; interrupt_token : Keeper_interrupt_token.t
  }

type autonomous_block =
  | Turn_busy of turn_in_flight option
  | Admission_paused
  | Shutdown_requested of Keeper_shutdown_types.Operation_id.t

(* The two lines that share the slot. A maintenance run takes the slot only
   when it is free and belongs to neither line. *)
type slot_line = Keeper_scheduling_laws.slot_line =
  | Sl_chat
  | Sl_autonomous

(* Who a free slot goes to when both lines have a turn to start. An operator
   who runs a message next -- run-next, or a message that interrupts the
   running turn -- chooses the chat line for the next turn. The chat line
   claims in its own queue order, which only run-next changes. Otherwise the
   lines alternate. The choice lasts until the next chat child starts. *)
type contended_slot = Keeper_scheduling_laws.contended_slot =
  | Cs_lines_alternate
  | Cs_operator_chose_chat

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
  | Operation_rejected of Chat_operation_store.error
  | Store_unavailable of string
  | Store_fenced of string
  | Owner_stopping
  | Owner_closed

type operation_stop =
  | Stopped_operations of { interrupted : bool; cancelled : int }
  | Stop_unconfirmed of string

type pending_stop =
  | Decided of operation_stop
  | After_child of (operation_stop, error) result Eio.Promise.t * unit Eio.Promise.t

type 'a stop_effect =
  | Performed of 'a
  | Permission_lost
  | Permission_uncertain of string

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

type operation_execution =
  | Operation_deferred
  | Operation_succeeded of { outcome_ref : string }
  | Operation_failed of
      { kind : Chat_operation.failure_kind
      ; detail : string
      ; issue : Connector_laws.issue option
      ; outcome_ref : string option
      }

type operation_executor =
  sw:Eio.Switch.t ->
  keeper_name:string ->
  claim:(unit -> (Chat_operation.t option, error) result) ->
  operation_execution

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

type 'a autonomous_response =
  | Autonomous_ran of 'a
  | Autonomous_busy of autonomous_block
  | Autonomous_raised of exn * Printexc.raw_backtrace

(* How an operation child ended, as far as the Owner can tell without asking
   the runner. The runner reports [operation_execution]; this records what the
   Owner itself did to the child. *)
type child_end =
  | Child_returned
  | Child_interrupted_by_operator
  | Child_stopped_by_owner
  | Child_raised

type child_completion =
  | Operation_child_finished of
      { execution : operation_execution
      ; ended : child_end
      }
  | Autonomous_child_finished :
      { outcome : ('a, exn * Printexc.raw_backtrace) result
      ; resolve : ('a autonomous_response, error) result Eio.Promise.u
      }
      -> child_completion

type current_input_checkpoint =
  { trace_id : Keeper_id.Trace_id.t
  ; session_root : string
  ; observation : Chat_operation_store.input_checkpoint_observation }

type history_clear_writer =
  { clear_child : Keeper_interrupt_token.t
  ; clear_authority : Keeper_history_clear.authority }

type input_response_writer =
  { response_child:Keeper_interrupt_token.t; response_operation:Operation_id.t;
    response_digest:string; response_authority:Keeper_input_wait_response.authority }

type input_checkpoint_writer =
  { input_trace : Keeper_id.Trace_id.t
  ; input_child : Keeper_interrupt_token.t
  ; input_lane : turn_lane
  ; input_reference : Keeper_checkpoint_ref.t option
  }

type input_checkpoint_change =
  | Autonomous_input of
      { checkpoint : Keeper_checkpoint_ref.t
      ; allow_turn_reset : bool
      }
  | Direct_input of
      { operation_id : Operation_id.t; execution_digest : string; call_id : string
      ; observed : Keeper_checkpoint_ref.t; checkpoint : Keeper_checkpoint_ref.t
      ; allow_turn_reset : bool }

type retired_input_cut =
  { operation_id:Operation_id.t; execution_digest:string;
    observed:Keeper_native_call.state; call:Keeper_native_call.t;
    cut:Keeper_input_history_cut.binding }

type preparation_wait_intent =
  { preparation_operation:Operation_id.t; preparation_digest:string;
    preparation_checkpoint:Keeper_semantic_execution.gate_checkpoint;
    preparation_failure:Agent_core.Error.t; preparation_child:Keeper_interrupt_token.t }

type prior_writers =
  | Prior_writers_exited
  | Prior_writers_unproven

type native_call_writer =
  | Writer_exited
  | Writer_unproven

module Call_id_set = Set.Make (String)

type _ command =
  | Exact_projection :
      (Keeper_owner_reducer.projection, error) result command
  | Apply_meta :
      Keeper_owner_reducer.meta_command * Keeper_input_birth.seed option
      -> (Keeper_meta_contract.keeper_meta option, error) result command
  | Exact_operation :
      Operation_id.t -> (Chat_operation.t option, error) result command
  | Operations_beginning_with :
      { prefix : Operation_id.t; counted : source:Yojson.Safe.t -> bool }
      -> (Chat_operation_store.id_prefix_match, error) result command
  | Enter_direct_preparation : {operation_id:Operation_id.t;execution_digest:string;child:Keeper_interrupt_token.t} ->
      (unit,error) result command
  | Direct_preparation_wait : Operation_id.t ->
      (Chat_operation_store.preparation_wait_observation option, error) result command
  | Wait_direct_preparation :
      { operation_id:Operation_id.t; execution_digest:string;
        observed:Keeper_semantic_execution.gate_checkpoint;
        failure:Agent_core.Error.t; child:Keeper_interrupt_token.t } ->
      (Chat_operation.t,error) result command
  | Retry_direct_preparation :
      { operation_id:Operation_id.t; expected_revision:int64; execution_digest:string } ->
      (Chat_operation.t,error) result command
  | Direct_checkpoint : Operation_id.t ->
      (Keeper_semantic_execution.gate_checkpoint option, error) result command
  | Begin_direct_input_response : {operation_id:Operation_id.t;
      observed:Keeper_semantic_execution.input_wait; child:Keeper_interrupt_token.t} ->
      (input_response_writer,error) result command
  | Prepare_direct_input_response : input_response_writer * Keeper_input_wait_response.plan ->
      (unit,error) result command
  | Commit_direct_input_response : input_response_writer * Keeper_input_wait_response.receipt ->
      (unit,error) result command
  | Direct_input_wait : Operation_id.t -> (Keeper_semantic_execution.input_wait option, error) result command
  | Direct_input_restart : Operation_id.t -> (Keeper_semantic_execution.input_restart option, error) result command
  | Defer_direct_input_wait : {operation_id:Operation_id.t; child:Keeper_interrupt_token.t;
      request:Agent_core.Agent_input_request.t} ->
      (Chat_operation.t, error) result command
  | Direct_native_call : Operation_id.t -> (Keeper_native_call.state, error) result command
  | Native_call_writer : string -> (native_call_writer, error) result command
  | Current_input_checkpoint : (current_input_checkpoint, error) result command
  | Input_checkpoint : Keeper_id.Trace_id.t -> (Chat_operation_store.input_checkpoint_observation, error) result command
  | Begin_history_clear : Keeper_interrupt_token.t -> (history_clear_writer, error) result command
  | Commit_history_clear : history_clear_writer * Keeper_history_clear.receipt -> (unit, error) result command
  | Begin_input_checkpoint : Keeper_id.Trace_id.t * Keeper_interrupt_token.t -> (input_checkpoint_writer, error) result command
  | Advance_input_checkpoint : input_checkpoint_writer * input_checkpoint_change ->
      (input_checkpoint_writer, error) result command
  | Bind_retired_input_cut : input_checkpoint_writer * retired_input_cut ->
      (input_checkpoint_writer, error) result command
  | Update_direct_native_call :
      {operation_id:Operation_id.t; execution_digest:string; change:Keeper_native_call.change} -> (unit, error) result command
  | Defer_direct_checkpoint :
      { operation_id : Operation_id.t; execution_digest : string;
        checkpoint : Keeper_semantic_execution.gate_checkpoint;
        receipt_waits : Keeper_semantic_execution.receipt_obligation list } ->
      (Chat_operation.t, error) result command
  | Receipt_arrived :
      { request_id : string; resolution : Keeper_semantic_execution.receipt_resolution } ->
      (Chat_operation_store.receipt_resolution_outcome, error) result command
  | Settle_lost_receipt :
      { request_id : string; retain : unit -> (unit, string) result } ->
      (Chat_operation_store.receipt_resolution_outcome, error) result command
  | Resume_direct_checkpoint :
      { operation_id : Operation_id.t; observed : Keeper_semantic_execution.gate_checkpoint } ->
      (unit, error) result command
  | Direct_runtime_retry : Operation_id.t ->
      (Keeper_semantic_execution.runtime_retry option, error) result command
  | Defer_direct_runtime_retry :
      { operation_id : Operation_id.t; execution_digest : string;
        continuation : Keeper_semantic_execution.runtime_retry; retry_wait : runtime_retry_wait option } ->
      (Chat_operation.t, error) result command
  | Resume_direct_runtime_retry :
      { operation_id : Operation_id.t; observed : Keeper_semantic_execution.runtime_retry } ->
      (unit, error) result command
  | Defer_direct_input_restart :
      { operation_id : Operation_id.t; execution_digest : string;
        restart : Keeper_semantic_execution.input_restart } ->
      (Chat_operation.t, error) result command
  | Begin_direct_input_restart : Operation_id.t ->
      (Keeper_semantic_execution.input_restart option, error) result command
  | Direct_gate_bindings : ((Operation_id.t * Keeper_semantic_execution.gate_binding) list, error) result command
  | Reconcile_direct_gate_binding : {operation_id:Operation_id.t; binding:Keeper_semantic_execution.gate_binding;
      waiting:Keeper_semantic_execution.gate_wait} -> (unit, error) result command
  | Direct_gate_waits : ((Operation_id.t * Keeper_semantic_execution.gate_wait_state) list, error) result command
  | Discharge_direct_gate : {operation_id:Operation_id.t; obligation:Keeper_semantic_execution.gate_obligation} -> (unit, error) result command
  | Direct_gate_state : Operation_id.t -> (Keeper_semantic_execution.gate_wait_state option, error) result command
  | Direct_gate_binding : Operation_id.t -> (Keeper_semantic_execution.gate_binding option, error) result command
  | Direct_gate_obligations : Operation_id.t -> (Keeper_semantic_execution.gate_obligation list, error) result command
  | Defer_direct_gate_reconciliation : {operation_id:Operation_id.t; execution_digest:string;
      binding:Keeper_semantic_execution.gate_binding; diagnostic:string} -> (Chat_operation.t, error) result command
  | Defer_direct_gate : {operation_id:Operation_id.t; execution_digest:string;
      waiting:Keeper_semantic_execution.gate_wait} -> (Chat_operation.t, error) result command
  | Resolve_direct_gate : {operation_id:Operation_id.t; resolution:Keeper_semantic_execution.gate_resolution} ->
      (Chat_operation.t, error) result command
  | Resume_direct_gate : {operation_id:Operation_id.t; waiting:Keeper_semantic_execution.gate_wait;
      resolution:Keeper_semantic_execution.gate_resolution} -> (unit, error) result command
  | Pause_and_interrupt : {target : interrupt_target; expected_control_token : string option} -> (pause_result * string, error) result command
  | Run_next_operation : { operation_id : Operation_id.t; observed : interrupt_target option;
      priority_predecessors : Operation_id.t list option } ->
      (run_next_result, error) result command
  | Submit_operation :
      { operation_id : Operation_id.t
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      }
      -> (operation_acceptance, error) result command
  | Submit_connector_operation :
      { operation_id : Operation_id.t; source : Yojson.Safe.t; input : Yojson.Safe.t
      ; offer : Keeper_fork_admission.offer option }
      -> (connector_acceptance, error) result command
  | Submit_interactive_operation :
      { operation_id : Operation_id.t; source : Yojson.Safe.t; input : Yojson.Safe.t
      ; intent : interactive_intent }
      -> (operation_acceptance * interactive_receipt, error) result command
  | List_queued_operations :
      { after_sequence : int64 option
      ; limit : int
      }
      -> (Chat_operation.t list, error) result command
  | Edit_queued_operation :
      { operation_id : Operation_id.t
      ; input : Yojson.Safe.t
      }
      -> (Chat_operation.t, error) result command
  | Move_queued_operation_to_end :
      Operation_id.t -> (Chat_operation.t, error) result command
  | Cancel_queued_operation :
      Operation_id.t -> (Chat_operation.t, error) result command
  | Stop_matching_operations :
      { matches : Yojson.Safe.t -> bool; authorize : unit -> (bool, string) result }
      -> (pending_stop, error) result command
  | Batch_operations : Chat_operation.Operation_id.t -> (Chat_operation.t list, error) result command
  | Claim_next_operation : Keeper_interrupt_token.t option -> (Chat_operation.t option, error) result command
  | Succeed_running_operation :
      { operation_id : Operation_id.t
      ; outcome_ref : string
      }
      -> (Chat_operation.t, error) result command
  | Observe_runtime_retry_waits : (unit, error) result command
  | Complete_restart_settlement :
      prior_writers * (Chat_operation_store.restart_native_call ->
        (Agent_core.Agent.execution_terminal_disposition option, string) result) ->
      (Chat_operation.t list, error) result command
  | Wake_operation_drain : (unit, error) result command
  | Offer_autonomous_turn :
      { offer : int
      ; run : unit -> 'a
      }
      -> ('a autonomous_response, error) result command
  | Withdraw_autonomous_turn : int -> (unit, error) result command
  | Run_maintenance_if_idle :
      { defer_to_chat : bool
      ; run : unit -> 'a
      }
      -> ('a autonomous_response, error) result command
  | Begin_shutdown :
      { operation_id : Keeper_shutdown_types.Operation_id.t }
      -> (begin_shutdown_result, error) result command
  | Rollback_shutdown :
      { operation_id : Keeper_shutdown_types.Operation_id.t }
      -> (rollback_shutdown_result, error) result command
  | Restore_shutdown :
      { operation_id : Keeper_shutdown_types.Operation_id.t }
      -> (restore_shutdown_result, error) result command
  | Transition_shutdown :
      { from_operation_id : Keeper_shutdown_types.Operation_id.t
      ; to_operation_id : Keeper_shutdown_types.Operation_id.t option
      }
      -> (transition_shutdown_result, error) result command
  | Await_idle_after_shutdown : (unit, error) result command
  | Child_finished : child_completion -> (unit, error) result command
  | Begin_stopping : (unit, error) result command

type packed_command =
  | Command : 'response command * 'response Eio.Promise.u -> packed_command

(* An autonomous turn requested while its line could not take the slot. The
   request is the autonomous line's input (RFC
   a-keeper-takes-every-waiting-message-in-one-turn 4.1-3): the Owner holds
   the turn itself and starts it when the line's turn comes, without asking
   the requesting fiber or reading the line's stores. *)
type parked_autonomous_turn =
  | Parked_autonomous_turn :
      { offer : int
      ; run : unit -> 'a
      ; resolve : ('a autonomous_response, error) result Eio.Promise.u
      }
      -> parked_autonomous_turn

(* Declared in Keeper_owner_signals so the runtime adapters can match it
   without depending on this module; see #28012. *)
exception Stop_active_child = Keeper_owner_signals.Stop_active_child

type child_cancel =
  { stop : unit -> unit
  ; interrupt : unit -> unit
  }

(* What a stop finds when it names the slot's occupant. *)
type interrupt_resolution =
  | Interrupt_now of (unit -> unit)
  | Interrupt_settling
  | Interrupt_maintenance_running
  | Interrupt_held_by_autonomous_turn
  | Interrupt_not_current

(* The metadata snapshot store and the chat operation store fail on their own
   terms and recover on their own terms, so each keeps its own fault slot.
   One shared slot coupled a chat-store outage to metadata commits: an
   operation fault refused the keeper's own pause and turn-runtime writes even
   though the metadata store was healthy (msx-retro-mania, 2026-09-14, #36203).
   A metadata persistence failure needs a process restart or an operator; it
   does not clear on a wake. *)
type metadata_fault = Metadata_persistence_failure of string

(* Why the Owner refuses operation-store work. Only
   [Operation_availability_failure] is retried: a stale SQLite handle heals by
   close+reopen at an idle wake. An integrity failure needs a process restart
   or an operator, so a wake must not churn the handle for it. *)
type operation_fault =
  | Operation_availability_failure of string
  | Operation_integrity_failure of string

let metadata_fault_detail (Metadata_persistence_failure detail) = detail

(* The integrity prefix matches [owner_error_of_operation_error], so the
   first refusal and every later one read the same. *)
let operation_fault_detail = function
  | Operation_availability_failure detail -> detail
  | Operation_integrity_failure detail ->
    "Keeper chat operation integrity failure: " ^ detail

(* How long the Owner waits before it retries an availability fence on its
   own, through its cooling-retry wake. A command retries the fence too, but
   a client that waits for the fence to lift sends none, so without this wake
   a healed store stays fenced until a restart (#36205). A store that is out of disk or permission heals on
   an operator's timescale, so a lift within two seconds of the heal is
   prompt; a persistent outage costs at most thirty close+reopen attempts a
   minute, and [set_operation_fault] logs only a changed detail. *)
let store_recovery_retry_sec = 2.0

let retain_operation_fault fault previous =
  match previous with
  | Some (Operation_integrity_failure _) -> previous
  | None | Some (Operation_availability_failure _) -> Some fault

type t =
  { keeper_name : string
  ; base_path : string
  ; admission_root : Keeper_registry_types.Registry_base_path.t
  ; mailbox : packed_command Eio.Stream.t
  ; projection : Keeper_owner_reducer.projection Atomic.t
  ; chat_control_token : string Atomic.t
  ; operation_projection : operation_projection Atomic.t
  ; turn_in_flight : turn_in_flight option Atomic.t
        (* The Owner's slot stays occupied through child settlement. The
           drain and external observers read this same publication. *)
  ; shutdown_operation_id : Keeper_shutdown_types.Operation_id.t option Atomic.t
  ; mutable operation_store : Chat_operation_store.t
  ; session_root : string
        (* The session root of this workspace: a retained checkpoint lives
           under [<session_root>/<scope>/<trace id>]. *)
  ; now : unit -> float
  ; closed : bool Atomic.t
  ; closed_p : unit Eio.Promise.t
  ; metadata_error : metadata_fault option ref
  ; meta_write_unsettled : bool Atomic.t
        (* A meta write of this Owner ended without a known outcome, so
           the file may hold the value that write carried while
           [projection] keeps the one before it. No later commit closes
           the gap: the store is fenced, or the drain is gone. Set before
           the row's readers are told, never cleared. *)
  ; operation_error : operation_fault option ref
  ; child_cancel : child_cancel option Atomic.t
  ; stopping_waiters : ((unit, error) result Eio.Promise.u) list ref
  ; shutdown_idle_waiters : ((unit, error) result Eio.Promise.u) list ref
  ; operation_runner : operation_runner option
        (* Kept on [t] for the rows that store recovery fails outside any
           child: their failure reaches the transcript, the journal and a
           waiting stream through the same hook as a child's. *)
  ; autonomous_offers : int Atomic.t
        (* Names each autonomous offer, so the fiber that made one can
           withdraw exactly that offer when it is cancelled. *)
  ; pending_restart_calls : Chat_operation_store.restart_native_call list ref
  ; inherited_calls : Call_id_set.t ref
        (* Calls Active in the store when this Owner started, before it claimed
           anything, and not bound by a claim since: the Running rows in
           [pending_restart_calls] and the rows an earlier restart requeued
           that nothing claimed. Restart settlement empties it.
           Owner-fiber-local. *)
  ; writer_exited_calls : Call_id_set.t ref
        (* Inherited calls the restart settlement did not close, admitted
           while every earlier writer had exited and not bound by a claim
           since. Process memory on purpose: "the writer exited" is a fact
           about this process image, and the next image settles again from the
           store. Owner-fiber-local. *)
  ; failed_at_start : Chat_operation.t list
        (* All durable [Failed] operations, including batch
           members and prior starts, so the transcript and event journal can
           retry incomplete recovery. Fixed at start; settlement identity
           makes repeated recovery idempotent. *)
  }

let error_to_string = function
  | Reducer_rejected error -> Keeper_owner_reducer.error_to_string error
  | Operation_rejected error -> Chat_operation_store.error_to_string error
  | Store_unavailable detail -> "keeper owner store unavailable: " ^ detail
  | Store_fenced detail -> "keeper owner store fenced; nothing was written: " ^ detail
  | Owner_stopping -> "keeper owner is stopping"
  | Owner_closed -> "keeper owner is closed"
;;

let input_response_error_to_string = function
  | Response_owner_error error -> error_to_string error
  | Response_installation_error error -> Keeper_input_wait_response.installation_error_to_string error
  | Response_intent_error {cause;_} ->
    "input response intent was not confirmed; canonical installation did not begin in this attempt: "
    ^ error_to_string cause
  | Response_commit_unconfirmed {cause;_} ->
    "input response files were installed but journal acknowledgement is unconfirmed; reconcile before retry: "
    ^ error_to_string cause
;;

let operation_error_kind = function
  | Chat_operation_store.Invalid_input _ -> Invalid_operation_input
  | Unknown_operation _ -> Unknown_operation
  | Not_queued _ | Not_running _ -> Operation_not_queued
  | Idempotency_conflict _ -> Operation_idempotency_conflict
  | Native_call_unsettled -> Operation_native_call_unsettled
  | Store_unavailable _ | Integrity_error _ -> Operation_store_unavailable
;;

let projection t = Atomic.get t.projection
let meta_write_unsettled t = Atomic.get t.meta_write_unsettled
let chat_control_token t = Atomic.get t.chat_control_token
let operation_projection t = Atomic.get t.operation_projection

let turn_in_flight t = Atomic.get t.turn_in_flight

let busy t = Option.is_some (turn_in_flight t) || (operation_projection t).queued_count > 0
let shutdown_operation_id t = Atomic.get t.shutdown_operation_id

let operation_projection_equal
      (left : operation_projection)
      (right : operation_projection)
  =
  Int.equal left.queued_count right.queued_count
  && Option.equal Float.equal left.oldest_queued_created_at right.oldest_queued_created_at
  && Bool.equal left.has_claimable_queued right.has_claimable_queued
  && Bool.equal left.channel_observation_due right.channel_observation_due
  && Option.equal Float.equal left.next_runtime_retry_wake right.next_runtime_retry_wake
  && Option.equal Operation_id.equal left.running_operation_id right.running_operation_id
  && Int.equal left.terminal_count right.terminal_count
  && Int.equal left.interrupted_count right.interrupted_count
  && Bool.equal left.store_unavailable right.store_unavailable
;;

let turn_in_flight_equal (left : turn_in_flight option) (right : turn_in_flight option) =
  match left, right with
  | None, None -> true
  | Some left, Some right ->
    left.lane = right.lane
    && Float.equal left.started_at right.started_at
    && Keeper_interrupt_token.equal left.interrupt_token right.interrupt_token
  | None, Some _ | Some _, None -> false
;;

let shutdown_operation_id_equal =
  Option.equal Keeper_shutdown_types.Operation_id.equal
;;

let publish_operation_projection t next =
  let previous = Atomic.get t.operation_projection in
  if not (operation_projection_equal previous next)
  then (
    Atomic.set t.operation_projection next;
    (* A fence raised or lifted changes whether the waiting queue can be
       served without any row changing. Clients holding a request whose
       acceptance is unknown wait for this event to read it again (#36205). *)
    if not (Bool.equal previous.store_unavailable next.store_unavailable)
    then
      Keeper_waiting_inventory_broadcast.changed
        ~base_path:t.base_path
        ~keeper_name:t.keeper_name
        ~source:Keeper_waiting_inventory_broadcast.Chat_operation;
    notify_state_change_observer ~keeper_name:t.keeper_name)
;;

let publish_turn_in_flight t next =
  let previous = Atomic.get t.turn_in_flight in
  if not (turn_in_flight_equal previous next)
  then (
    Atomic.set t.turn_in_flight next;
    Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name;
    notify_state_change_observer ~keeper_name:t.keeper_name)
;;

let publish_shutdown_operation_id t next =
  let previous = Atomic.get t.shutdown_operation_id in
  if not (shutdown_operation_id_equal previous next)
  then (
    Atomic.set t.shutdown_operation_id next;
    if Option.is_none next then
      Keeper_lifecycle_reservation.notify_reopened
        ~base_path:(Keeper_registry_types.Registry_base_path.to_string t.admission_root);
    Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name;
    notify_state_change_observer ~keeper_name:t.keeper_name)
;;

let turn_lane_to_string = function
  | Autonomous -> "autonomous"
  | Chat_operation -> "chat_operation"
  | Maintenance -> "maintenance"
;;

let autonomous_block_kind = function
  | Admission_paused -> "admission_paused"
  | Turn_busy _ -> "turn_busy"
  | Shutdown_requested _ -> "shutdown_requested"
;;

let autonomous_block_to_string = function
  | Admission_paused -> "reason=admission_paused"
  | Turn_busy None -> "reason=turn_busy holder=unpublished"
  | Turn_busy (Some { lane; started_at }) ->
    Printf.sprintf
      "reason=turn_busy holder_lane=%s holder_started_at=%.17g"
      (turn_lane_to_string lane)
      started_at
  | Shutdown_requested operation_id ->
    Printf.sprintf
      "reason=shutdown_requested operation_id=%s"
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
;;

let autonomous_block_to_yojson = function
  | Admission_paused -> `Assoc ["kind", `String "admission_paused"]
  | Turn_busy in_flight ->
    let holder =
      match in_flight with
      | None -> `Null
      | Some { lane; started_at } ->
        `Assoc
          [ "lane", `String (turn_lane_to_string lane)
          ; "started_at", `Float started_at
          ]
    in
    `Assoc [ "kind", `String "turn_busy"; "holder", holder ]
  | Shutdown_requested operation_id ->
    `Assoc
      [ "kind", `String "shutdown_requested"
      ; ( "operation_id"
        , `String (Keeper_shutdown_types.Operation_id.to_string operation_id) )
      ]
;;

(* A command the mailbox took as the owner closed is enqueued: the owner
   has it, so its caller waits for the answer instead of being told the owner
   refused it. *)
let enqueue_unless_closed mailbox command ~closed =
  Watched_work.run
    (fun () ->
       Eio.Stream.add mailbox command;
       `Enqueued)
    ~watcher:(fun () ->
       Eio.Promise.await closed;
       `Closed)
;;

(* When the owner answers a command it has taken.

   [In_its_drain_step]: the step that takes the command decides it, commits
   whatever it changes and answers before taking the next one. Nothing in that
   step waits on a child.

   [Possibly_when_the_child_finishes]: the step may park the resolver until the
   running child finishes. [Cancel_queued_operation] waits when that child can
   still publish events for the operation. [Await_idle_after_shutdown] and [Begin_stopping] wait
   for an active child; [Run_maintenance_if_idle] answers with the turn it
   admitted, when that turn ends; [Offer_autonomous_turn] can also wait for the
   turn that holds the slot to end before its own turn starts. *)
type answer =
  | In_its_drain_step
  | Possibly_when_the_child_finishes

let answer : type response. response command -> answer = function
  | Exact_projection -> In_its_drain_step
  | Apply_meta _ -> In_its_drain_step
  | Exact_operation _ -> In_its_drain_step
  | Operations_beginning_with _ -> In_its_drain_step
  | Enter_direct_preparation _ | Direct_preparation_wait _ | Wait_direct_preparation _ | Retry_direct_preparation _ -> In_its_drain_step
  | Direct_checkpoint _ -> In_its_drain_step
  | Begin_direct_input_response _ | Prepare_direct_input_response _ | Commit_direct_input_response _ -> In_its_drain_step
  | Direct_native_call _ | Native_call_writer _ | Direct_input_wait _ | Defer_direct_input_wait _ -> In_its_drain_step
  | Direct_input_restart _ -> In_its_drain_step
  | Current_input_checkpoint | Input_checkpoint _ | Begin_input_checkpoint _ | Advance_input_checkpoint _
  | Begin_history_clear _ | Commit_history_clear _ -> In_its_drain_step
  | Update_direct_native_call _ | Bind_retired_input_cut _ -> In_its_drain_step
  | Defer_direct_checkpoint _ -> In_its_drain_step
  | Receipt_arrived _ -> In_its_drain_step
  | Settle_lost_receipt _ -> In_its_drain_step
  | Resume_direct_checkpoint _ -> In_its_drain_step
  | Direct_runtime_retry _ -> In_its_drain_step
  | Defer_direct_runtime_retry _ -> In_its_drain_step
  | Resume_direct_runtime_retry _ -> In_its_drain_step
  | Defer_direct_input_restart _ -> In_its_drain_step
  | Begin_direct_input_restart _ -> In_its_drain_step
  | Direct_gate_bindings -> In_its_drain_step
  | Reconcile_direct_gate_binding _ -> In_its_drain_step
  | Direct_gate_waits -> In_its_drain_step
  | Discharge_direct_gate _ -> In_its_drain_step
  | Direct_gate_state _ -> In_its_drain_step
  | Direct_gate_binding _ -> In_its_drain_step
  | Direct_gate_obligations _ -> In_its_drain_step
  | Defer_direct_gate_reconciliation _ -> In_its_drain_step
  | Defer_direct_gate _ -> In_its_drain_step
  | Resolve_direct_gate _ -> In_its_drain_step
  | Resume_direct_gate _ -> In_its_drain_step
  | Pause_and_interrupt _ -> In_its_drain_step
  | Run_next_operation _ -> In_its_drain_step
  | Submit_operation _ -> In_its_drain_step
  | Submit_connector_operation _ -> In_its_drain_step
  | Submit_interactive_operation _ -> In_its_drain_step
  | List_queued_operations _ -> In_its_drain_step
  | Edit_queued_operation _ -> In_its_drain_step
  | Move_queued_operation_to_end _ -> In_its_drain_step
  | Cancel_queued_operation _ -> Possibly_when_the_child_finishes
  | Stop_matching_operations _ -> In_its_drain_step
  | Batch_operations _ -> In_its_drain_step
  | Claim_next_operation _ -> In_its_drain_step
  | Succeed_running_operation _ -> In_its_drain_step
  | Observe_runtime_retry_waits | Wake_operation_drain | Complete_restart_settlement _ -> In_its_drain_step
  | Offer_autonomous_turn _ -> Possibly_when_the_child_finishes
  | Withdraw_autonomous_turn _ -> In_its_drain_step
  | Run_maintenance_if_idle _ -> Possibly_when_the_child_finishes
  | Begin_shutdown _ -> In_its_drain_step
  | Rollback_shutdown _ -> In_its_drain_step
  | Restore_shutdown _ -> In_its_drain_step
  | Transition_shutdown _ -> In_its_drain_step
  | Await_idle_after_shutdown -> Possibly_when_the_child_finishes
  | Child_finished _ -> In_its_drain_step
  | Begin_stopping -> Possibly_when_the_child_finishes
;;

let await_response ~closed response =
  Watched_work.run
    (fun () -> Eio.Promise.await response)
    ~watcher:(fun () ->
       Eio.Promise.await closed;
       Error Owner_closed)
;;

let request t command =
  let ask () =
    if Atomic.get t.closed
    then Error Owner_closed
    else (
      let response, resolve = Eio.Promise.create () in
      match
        enqueue_unless_closed t.mailbox (Command (command, resolve)) ~closed:t.closed_p
      with
      | `Closed -> Error Owner_closed
      | `Enqueued ->
        (* A response that arrived as the owner closed is the answer: the
           command ran, and its caller must not be told the owner was closed
           to it. [Fiber.first] kept whichever wake-up was queued first, and a
           closing owner queues its close ahead of the response it settled in
           the same pass. *)
        await_response ~closed:t.closed_p response)
  in
  match answer command with
  | In_its_drain_step ->
    (* A cancelled caller stays until the owner has answered. Callers change
       the owner inside an authority they release on return:
       [Keeper_owner_registry.apply_meta] holds the keeper's lifecycle key lock
       and reservation across its write. Leaving early would release them while
       the write is still queued, and it would commit after another holder took
       them. The drain records a chat child's row before returning its claim.

       The handover is inside the protected region too. [enqueue_unless_closed]
       races the add against the owner's close with [Fiber.first], and
       [Fiber.first] raises its caller's cancellation even when the add has
       already returned (eio 1.3 fiber.ml [any_gen]: [(OK _ | New), Some ex]).
       Protecting only the wait left that return as a window: the owner took
       the command and ran it while its caller left. Every release build for
       0.35.18 hit it.

       Both waits end when the owner drains or closes, and a drain step never
       waits on a child. A cancelled caller blocked on a full mailbox therefore
       waits for room, and its command then runs. *)
    Eio.Cancel.protect ask
  | Possibly_when_the_child_finishes ->
    (* A cancelled caller leaves. The answer may wait for the child, and the
       caller can be that child: a turn asking [Await_idle_after_shutdown]
       waits for its own end. Under a protected wait an operator interrupt
       could not unwind it, so the slot was never released. None of these
       callers holds an authority across the wait. A command already handed
       over still runs after its caller left. *)
    ask ()
;;

(* Hand a command over without reading the answer.

   The settle path needs this. A child that an interrupt just cancelled still
   has to tell the owner it finished, and its [Child_finished] answer is
   discarded anyway; asking for that answer would have to survive the child's
   own cancellation. Only the handover is protected here, and the mailbox
   drains continuously, so the protected region ends with the owner's next
   take rather than with its answer. *)
let notify t command =
  if not (Atomic.get t.closed)
  then (
    let _, resolve = Eio.Promise.create () in
    Eio.Cancel.protect (fun () ->
      match
        enqueue_unless_closed t.mailbox (Command (command, resolve)) ~closed:t.closed_p
      with
      | `Enqueued | `Closed -> ()))
;;

(* The first fault is otherwise visible only as [store_unavailable = true] in
   the projection; the detail resurfaces later as a rejected meta commit and
   reads as if that commit were the cause. Log the onset once, at the source. *)
(* The memory health row measures the Librarian gap on the meta's trace and
   has none to measure without a meta. *)
let memory_health_moved ~base_path ~keeper_name =
  Keeper_memory_health_input.written
    ~keepers_dir:(Common.keepers_runtime_dir_of_base ~base_path)
    ~keeper_id:keeper_name
;;

(* The stored metas name the Keepers that the runtime document lists
   ([Keeper_meta_store.persisted_keeper_names_result]). An Owner writes and
   removes its Keeper's meta; the only other change is moving an unreadable
   meta aside, which announces itself. A write that creates or removes the
   meta changes that list. *)
let creates_or_removes_meta = function
  | Keeper_owner_reducer.Create_snapshot _ | Keeper_owner_reducer.Remove_snapshot _ -> true
  | Keeper_owner_reducer.No_persistence | Keeper_owner_reducer.Replace_snapshot _ -> false
;;

let set_metadata_fault t ~moves_roster detail =
  match !(t.metadata_error) with
  | Some _ -> () (* Sticky until restart; the first detail is the cause. *)
  | None ->
    t.metadata_error := Some (Metadata_persistence_failure detail);
    Atomic.set t.meta_write_unsettled true;
    Log.Keeper.error ~keeper_name:t.keeper_name
      "keeper Owner metadata store fenced: %s" detail;
    (* A failed durable replace or remove can still have changed the file
       before its durability became uncertain. Revalidate that observation. *)
    Keeper_row_broadcast.changed ~keeper_name:t.keeper_name;
    if moves_roster then Keeper_row_broadcast.roster_changed ();
    memory_health_moved ~base_path:t.base_path ~keeper_name:t.keeper_name;
    notify_state_change_observer ~keeper_name:t.keeper_name
;;

let set_operation_fault t fault =
  let previous = !(t.operation_error) in
  let next = retain_operation_fault fault previous in
  t.operation_error := next;
  match previous, next with
  | None, Some fault ->
    Log.Keeper.error ~keeper_name:t.keeper_name
      "keeper Owner operation store fenced: %s" (operation_fault_detail fault)
  | Some before, Some after
    when operation_fault_detail before <> operation_fault_detail after ->
    Log.Keeper.error ~keeper_name:t.keeper_name
      "keeper Owner operation store fault replaced: %s" (operation_fault_detail after)
  | Some _, Some _ | None, None | Some _, None -> ()
;;

let commit ~on_uncertain store transition =
  let attempt write =
    match write () with
    | result -> result
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      (* A write or unlink can have taken effect before it raises. The
         observation is advisory; it must not replace that exception. *)
      (try on_uncertain () with _ -> ());
      Printexc.raise_with_backtrace exn backtrace
  in
  match transition.Keeper_owner_reducer.persistence with
  | Keeper_owner_reducer.No_persistence -> Ok transition.state
  | Create_snapshot meta | Replace_snapshot meta ->
    (match attempt (fun () -> store.replace meta) with
     | Ok () -> Ok transition.state
     | Error detail -> Error (Store_unavailable detail))
  | Remove_snapshot meta ->
    (match attempt (fun () -> store.remove meta) with
     | Ok () -> Ok transition.state
     | Error detail -> Error (Store_unavailable detail))
;;

let health_metadata_equal before after =
  Option.equal
    (fun (left : Keeper_meta_contract.keeper_meta)
         (right : Keeper_meta_contract.keeper_meta) ->
      Bool.equal left.paused right.paused
      && left.activation_mode = right.activation_mode
      && left.latched_reason = right.latched_reason
      && (not left.paused || String.equal left.updated_at right.updated_at))
    before after
;;

(* A write that raised may have taken effect, so its readers are told as if
   it had. [unsettled] is set before anyone is told: a reader woken by the
   announcement must already find that the projection no longer stands for
   the file. The row is announced next: the observer may re-raise a
   cancellation of this fiber, and the row's readers must still hear. *)
let observe_uncertain_write ~unsettled ~base_path ~keeper_name ~moves_roster () =
  Atomic.set unsettled true;
  Keeper_row_broadcast.changed ~keeper_name;
  if moves_roster then Keeper_row_broadcast.roster_changed ();
  memory_health_moved ~base_path ~keeper_name;
  notify_state_change_observer ~keeper_name
;;

let apply_transition t store old_state transition =
  let moves_roster = creates_or_removes_meta transition.Keeper_owner_reducer.persistence in
  match commit
    ~on_uncertain:
      (observe_uncertain_write
         ~unsettled:t.meta_write_unsettled
         ~base_path:t.base_path
         ~keeper_name:t.keeper_name
         ~moves_roster)
    store transition with
  | Error (Store_unavailable detail as error) ->
    set_metadata_fault t ~moves_roster detail;
    Error (old_state, error)
  | Error
      (Reducer_rejected _ | Operation_rejected _ | Store_fenced _ | Owner_stopping
      | Owner_closed as error) ->
    Error (old_state, error)
  | Ok state ->
    let before = (Keeper_owner_reducer.projection old_state).meta in
    let pause_identity = Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused, meta.latched_reason) in
    (* Creating or deleting the meta moves the identity between [None] and
       [Some], so those commits rotate the token too. The turns answer lists
       the Keepers whose meta is stored, so the signal below also tells its
       readers that a Keeper appeared or left. *)
    let token_rotated = pause_identity before <> pause_identity transition.projection.meta in
    if token_rotated then
      Atomic.set t.chat_control_token (Random_id.uuid_v7 ());
    Atomic.set t.projection transition.projection;
    if token_rotated then
      Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name;
    (match transition.persistence with
     | Keeper_owner_reducer.No_persistence -> ()
     | Keeper_owner_reducer.Create_snapshot _ | Keeper_owner_reducer.Replace_snapshot _
     | Keeper_owner_reducer.Remove_snapshot _ ->
       Keeper_row_broadcast.changed ~keeper_name:t.keeper_name;
       if moves_roster then Keeper_row_broadcast.roster_changed ());
    (* Only a new trace, a created meta or a removed one moves the memory
       health row. *)
    let trace =
      Option.map (fun (meta : Keeper_meta_contract.keeper_meta) ->
        meta.Keeper_meta_contract.runtime.trace_id)
    in
    if not
         (Option.equal Keeper_id.Trace_id.equal (trace before)
            (trace transition.projection.meta))
    then memory_health_moved ~base_path:t.base_path ~keeper_name:t.keeper_name;
    if not (health_metadata_equal before transition.projection.meta) then
      notify_state_change_observer ~keeper_name:t.keeper_name;
    Ok state
;;

(* What the Owner found when a child ended with its native call possibly open. *)
type native_call_at_settlement =
  | Native_call_settleable
  | Native_call_effect_unknown
  | Native_call_left_for_restart_recovery
  | Native_call_closed_without_disposition

(* What to do with a native call that is still Active when its child ended. *)
type active_native_call_policy =
  | Close_active_call
  | Leave_active_call_for_restart

let native_call_unknown_effect_success_detail =
  "turn reported success, but its native call has an unknown effect; recorded as failed"
;;

(* An Active call has two futures. Leaving it lets the next process requeue the
   operation and resume the same call from its checkpoint, which is right when
   a restart is what ended the child: the Owner is stopping. Closing it is
   permanent and records an unknown effect. Any other failure closes it: no
   restart is coming to resume the call in this process, and a Running row
   with no child would hold the Keeper's queue until one did. That holds
   whether or not this process bound the call, so a claim that could not open
   an inherited call closes it too, and an operation lost to a momentary
   failure stays lost (operator decision, RFC
   restart-resumes-running-chat-operations 4.3). An operator interrupt is a
   permanent cancel, so it closes even on a stopping Owner. A deferral is
   settled without consulting this policy. Each failure kind is listed so that
   a new one has to take a side. *)
let active_native_call_policy ~owner_stopping ~ended execution =
  match ended with
  | Child_interrupted_by_operator | Child_raised -> Close_active_call
  | Child_stopped_by_owner -> Leave_active_call_for_restart
  | Child_returned ->
    (match execution with
     | Operation_succeeded _ -> Close_active_call
     | Operation_deferred -> Leave_active_call_for_restart
     | Operation_failed { kind; _ } ->
       (match kind with
        | Chat_operation.Turn_cancelled
        | Chat_operation.Interrupted_by_restart
        | Chat_operation.Turn_exception
        | Chat_operation.Store_unavailable
        | Chat_operation.No_queued_operation
        | Chat_operation.Invalid_input
        | Chat_operation.Turn_invariant
        | Chat_operation.Delivery_failed ->
          if owner_stopping then Leave_active_call_for_restart else Close_active_call))
;;

let owner_error_of_operation_error = function
  | Chat_operation_store.Store_unavailable detail -> Store_unavailable detail
  | Integrity_error detail ->
    Store_unavailable ("Keeper chat operation integrity failure: " ^ detail)
  | (Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
    | Idempotency_conflict _ | Native_call_unsettled) as error ->
    Operation_rejected error
;;

let run_operation_store ~label f =
  try Systhread_host.run ~label f with
  (* [Systhread_host.run] awaits — a cancellation point. Folding Cancelled
     into [Store_unavailable] misreported keeper cancellation as a store
     outage and let the owner continue past its own cancellation. *)
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Error
      (Chat_operation_store.Store_unavailable
         (Printf.sprintf "%s raised: %s" label (Printexc.to_string exn)))
;;

let operation_projection_of_inventory ~channel_observation_due ~has_claimable_queued ~next_runtime_retry_wake inventory =
  { queued_count = inventory.Chat_operation_store.queued_count
  ; oldest_queued_created_at = inventory.oldest_queued_created_at
  ; has_claimable_queued
  ; channel_observation_due
  ; next_runtime_retry_wake
  ; running_operation_id = inventory.running_operation_id
  ; terminal_count = inventory.terminal_count
  ; interrupted_count = inventory.interrupted_count
  ; store_unavailable = false
  }
;;

let read_operation_projection ~meta ~base_path ~keeper operation_store ~now =
  run_operation_store ~label:"keeper chat operation projection" (fun () ->
    let open Result.Syntax in
    let* inventory = Chat_operation_store.inventory operation_store in
    let stale = ref false in
    let* has_claimable_queued =
      if inventory.Chat_operation_store.queued_count = 0 then Ok false
      else Chat_operation_store.has_claimable_queued
        ~may_start:(Keeper_fork_order.may_start ~base_path ~keeper ~meta
          ~unavailable:(fun () -> stale := true)) operation_store ~now
    in
    (* Read eligibility and its next time transition using the same instant.
       If the deadline passes before the sleeper is armed, the cached deadline
       still schedules an immediate wake instead of disappearing from a scan. *)
    let* next_runtime_retry_wake =
      Chat_operation_store.next_runtime_retry_wake operation_store ~now
    in
    Ok (operation_projection_of_inventory
          ~channel_observation_due:!stale ~has_claimable_queued ~next_runtime_retry_wake inventory))
;;

let read_current_projection t store =
  read_operation_projection ~meta:(projection t).meta ~base_path:t.base_path ~keeper:t.keeper_name store
;;

let reopen_operation_store_if_missing t =
  let path = Chat_operation_store.path t.operation_store in
  let path_exists =
    run_operation_store ~label:"probe Keeper chat operation store path" (fun () ->
      Ok (Sys.file_exists path))
  in
  match path_exists with
  | Error error -> Error (owner_error_of_operation_error error)
  | Ok true -> Ok ()
  | Ok false ->
    let prepare_parent =
      run_operation_store ~label:"recreate Keeper chat operation store parent" (fun () ->
        let parent = Filename.dirname path in
        (try Unix.mkdir parent 0o755 with
         | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
        if Sys.is_directory parent
        then Ok ()
        else
          Error
            (Chat_operation_store.Store_unavailable
               (Printf.sprintf
                  "Keeper chat operation store parent is not a directory: %s"
                  parent)))
    in
    (match prepare_parent with
     | Error error -> Error (owner_error_of_operation_error error)
     | Ok () ->
       (match
          run_operation_store ~label:"close purged Keeper chat operation store" (fun () ->
            Chat_operation_store.close t.operation_store)
        with
        | Error error -> Error (owner_error_of_operation_error error)
        | Ok () ->
          (match
             run_operation_store ~label:"reopen purged Keeper chat operation store" (fun () ->
               Chat_operation_store.open_or_create ~path)
           with
           | Error error -> Error (owner_error_of_operation_error error)
           | Ok operation_store ->
             (match read_current_projection t operation_store ~now:(t.now ())
                     |> Result.map_error owner_error_of_operation_error with
              | Error error ->
                ignore (Chat_operation_store.close operation_store : (unit, _) result);
                Error error
              | Ok projection ->
                t.operation_store <- operation_store;
                t.operation_error := None;
                publish_operation_projection t projection;
                Ok ()))))
;;

let mark_operation_store_unavailable t =
  let projection = Atomic.get t.operation_projection in
  publish_operation_projection t { projection with store_unavailable = true }
;;

let record_operation_error t error =
  (match error with
   | Chat_operation_store.Store_unavailable detail ->
     set_operation_fault t (Operation_availability_failure detail);
     mark_operation_store_unavailable t
   | Chat_operation_store.Integrity_error detail ->
     set_operation_fault t (Operation_integrity_failure detail);
     mark_operation_store_unavailable t
   | Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
   | Idempotency_conflict _ | Native_call_unsettled -> ());
  owner_error_of_operation_error error
;;

(* Only a Chat_operation child claims operation rows and can leave a Running
   row mid-settlement; an Autonomous or Maintenance turn reaches the operation
   store only through this Owner fiber, which reopens serially. The reopen
   guard is therefore the chat lane, not "any child in flight": fencing
   recovery behind every lane is what kept msx-retro-mania fenced for 25
   minutes while its autonomous turn ran without pause (2026-09-14, #36203). *)
let chat_child_in_flight t =
  match Atomic.get t.turn_in_flight with
  | Some { lane = Chat_operation; _ } -> true
  | Some { lane = Autonomous | Maintenance; _ } | None -> false
;;

(* A queue cancel settles its batch with no child, so no execution
   settlement reaches the runner. The batch is read back as the cancel
   committed it and handed to the runner before the cancel answers. A read or
   hook that fails is logged: the Cancelled rows stand, and the response's
   heartbeat or a reattach still sends the run's end from them. *)
let project_queued_cancellation t operation_id =
  match t.operation_runner with
  | None -> ()
  | Some runner ->
    let log_pending detail =
      Log.Keeper.error ~keeper_name:t.keeper_name
        "chat operation cancellation projection pending operation=%s: %s"
        (Chat_operation.Operation_id.to_string operation_id) detail in
    (match
       run_operation_store ~label:"read cancelled queue batch" (fun () ->
         Chat_operation_store.batch_operations t.operation_store ~operation_id)
       |> Result.map_error (record_operation_error t)
     with
     | Error error -> log_pending (error_to_string error)
     | Ok operations ->
       (try runner.on_queued_operation_cancelled ~keeper_name:t.keeper_name ~operations with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> log_pending ("projection raised: " ^ Printexc.to_string exn)))
;;

(* Every batch a restart settlement just failed, read back as committed. The
   settlement interrupts a batch's head; the store fails its members with it. *)
let interrupted_batches operation_store interrupted =
  let open Result.Syntax in
  let* reversed =
    List.fold_left
      (fun result (operation : Chat_operation.t) ->
         let* reversed = result in
         let* members =
           Chat_operation_store.batch_operations operation_store
             ~operation_id:operation.operation_id
         in
         Ok (List.rev_append members reversed))
      (Ok []) interrupted
  in
  Ok (List.rev reversed)
;;

(* A restart settles the turns it cut off with no child, so no execution
   settlement reaches the runner. Only what this settlement failed goes to
   it: {!failed_operations_at_start} holds every Failed row, and a runner
   that calls out once per row would repeat them on every start. A hook that
   raises is logged; the Failed rows stand. *)
let project_interrupted_by_restart ~operation_runner ~keeper_name operations =
  match operation_runner, operations with
  | None, _ | Some _, [] -> ()
  | Some runner, _ :: _ ->
    (try runner.on_interrupted_by_restart ~keeper_name ~operations with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Log.Keeper.error ~keeper_name "restart interruption projection raised: %s"
         (Printexc.to_string exn))
;;

(* At start the read-back runs only for a runner, outside the startup reads:
   a projection that cannot read its batches is logged, and the Owner still
   starts on the Failed rows the settlement committed. *)
let project_interrupted_at_start ~operation_runner ~keeper_name operation_store interrupted =
  match operation_runner, interrupted with
  | None, _ | Some _, [] -> ()
  | Some _, _ :: _ ->
    (match
       run_operation_store ~label:"read restart-interrupted batches" (fun () ->
         interrupted_batches operation_store interrupted)
     with
     | Error error ->
       Log.Keeper.error ~keeper_name "restart interruption projection pending: %s"
         (error_to_string (owner_error_of_operation_error error))
     | Ok operations -> project_interrupted_by_restart ~operation_runner ~keeper_name operations)
;;

(* [settled] are the rows as read before settlement, still Running. Each batch
   is read back as committed, so the hook sees the Failed rows it projects.
   A projection that does not land is logged and stays retryable: the Failed
   row is immutable and every start projects all Failed rows again. *)
let project_settled_after_recovery t settled =
  match t.operation_runner with
  | None -> ()
  | Some runner ->
    List.iter (fun (interrupted : Chat_operation.t) ->
      let operation_id = interrupted.operation_id in
      let log_pending detail =
        Log.Keeper.error ~keeper_name:t.keeper_name
          "chat operation projection pending operation=%s: %s"
          (Chat_operation.Operation_id.to_string operation_id) detail in
      match
        run_operation_store ~label:"read store recovery settlement" (fun () ->
          Chat_operation_store.batch_operations t.operation_store ~operation_id)
        |> Result.map_error (record_operation_error t)
      with
      | Error error -> log_pending (error_to_string error)
      | Ok operations ->
        (match operations with
         | { Chat_operation.state = Failed { failure; _ }; _ } :: _ ->
           (try
              runner.on_execution_settled ~keeper_name:t.keeper_name
                ~claimed_operation_id:(Some operation_id) ~operations
                ~execution:
                  (Operation_failed
                     { kind = failure.kind
                     ; detail = failure.detail
                     ; issue = None
                     ; outcome_ref = failure.outcome_ref
                     })
            with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> log_pending ("projection raised: " ^ Printexc.to_string exn))
         | [] -> log_pending "its batch has no rows after settlement"
         | { Chat_operation.state = Queued | Running _ | Succeeded _ | Cancelled _; _ } :: _ ->
           log_pending "it is not Failed after settlement"))
      settled
;;

(* Recovery runs before the command it guards touches the store, so whatever
   recovery meets, that command wrote nothing and the fence still stands:
   every recovery failure is [Store_fenced], never [Store_unavailable], whose
   commit may have landed, and never [Operation_rejected], which a client
   reads as an answer about its own request (#36205). An integrity failure
   names itself as [operation_fault_detail] does, so this refusal and every
   later one read the same. *)
let fenced_by_recovery t (error : Chat_operation_store.error) =
  let (_ : error) = record_operation_error t error in
  match error with
  | Chat_operation_store.Store_unavailable detail -> Store_fenced detail
  | Integrity_error detail ->
    Store_fenced (operation_fault_detail (Operation_integrity_failure detail))
  | Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
  | Idempotency_conflict _ | Native_call_unsettled ->
    Store_fenced (Chat_operation_store.error_to_string error)
;;

let recover_operation_availability t =
  match !(t.operation_error) with
  | None -> Ok ()
  | Some (Operation_integrity_failure _ as fault) ->
    Error (Store_fenced (operation_fault_detail fault))
  | Some (Operation_availability_failure detail) when chat_child_in_flight t ->
    Error (Store_fenced detail)
  | Some (Operation_availability_failure _) ->
    (* The Owner mailbox excludes all store commands here, and no Chat_operation
       child holds the handle (an Autonomous or Maintenance turn reaches the
       store only through this fiber). Reopening is not permission to replay a
       command: only authoritative queued/terminal rows determine the next
       action. *)
    let recovered = run_operation_store ~label:"recover Keeper operation store" (fun () ->
      let open Result.Syntax in
      let path = Chat_operation_store.path t.operation_store in
      let* () = Chat_operation_store.close t.operation_store in
      Chat_operation_store.open_existing ~path)
    in
    (match recovered with
     | Error error -> Error (fenced_by_recovery t error)
     | Ok operation_store ->
       t.operation_store <- operation_store;
       (match Chat_operation_store.block_preparing_operations operation_store ~now:(t.now ()) with
        | Error error -> Error (fenced_by_recovery t error)
        | Ok () ->
       (* No Chat_operation child is in flight, so nothing in this process
          will commit a Running row: either the outage refused its child's
          terminal commit, or the child left its native call Active. A row
          with a durable continuation goes back to the queue and resumes. An
          Active call does not: this process ran it, and the refused commit
          may be this Owner closing it, so the store closes it as an unknown
          effect. Those rows and the rest fail as [Store_unavailable], which
          names what took the result away without claiming completion or that
          no external effect happened. *)
       (match
          run_operation_store ~label:"settle Keeper chat operations after store recovery"
            (fun () ->
              Chat_operation_store.settle_running_without_executor operation_store
                ~cause:Chat_operation_store.After_store_recovery ~now:(t.now ()))
        with
        | Error error -> Error (fenced_by_recovery t error)
        | Ok settled ->
       (match read_current_projection t operation_store ~now:(t.now ()) with
        | Error error -> Error (fenced_by_recovery t error)
        | Ok projection ->
          (match projection.running_operation_id with
           | Some operation_id ->
             Error
               (fenced_by_recovery t
                  (Chat_operation_store.Integrity_error
                     (Printf.sprintf
                        "operation %s is still Running after store recovery settled it"
                        (Chat_operation.Operation_id.to_string operation_id))))
           | None ->
             t.operation_error := None;
             publish_operation_projection t projection;
             project_settled_after_recovery t settled;
             Log.Keeper.info ~keeper_name:t.keeper_name
               "keeper Owner operation store recovered queued=%d settled=%d"
               projection.queued_count (List.length settled);
             Ok ())))))
;;

(* Remove the retained files that the store's confirmed commits released.
   This runs in the Owner fiber after the store call returns and before the
   command's caller resumes, so the caller cannot retain the same file again
   while it is being removed.

   The session lock is tried, never waited for. Its holder may be a long
   canonical save, a Librarian publication or another process, and waiting
   would stall every command in this mailbox behind it, with no bound across
   processes. A released file is named by no execution, so leaving it is
   safe and [Keeper_retained_checkpoint_sweep] removes it at the next startup.
   A failed removal is logged the same way; the command result stands. *)
let release_committed_checkpoints ~keeper_name ~session_root operation_store =
  List.iter (fun released ->
    let sha256 = (Chat_operation_store.released_reference released).Keeper_checkpoint_ref.sha256 in
    match Keeper_checkpoint_store.release_retained ~session_root released with
    | Ok () -> ()
    | Error Keeper_checkpoint_store.Lock_held_elsewhere ->
      Log.Keeper.info ~keeper_name
        "released retained checkpoint %s is left for the startup sweep: its session lock is held"
        sha256
    | Error (Keeper_checkpoint_store.Release_failed detail) ->
      Log.Keeper.warn ~keeper_name "released retained checkpoint %s was not removed: %s"
        sha256 detail)
    (Chat_operation_store.take_released_checkpoints operation_store)
;;

(* What one restart settlement did with the calls it found Active on Running
   rows, for the operator. [routine] entries stay below the level the log file
   keeps, so this one is Info. A requeued operation ends in the operation
   store like any other; the same id in the next start's entry is an operation
   that was cut off again. Nothing reads the entry back to decide anything. *)
let log_restart_settlement ~keeper_name ~observations ~interrupted_here =
  let ids keep =
    List.filter_map
      (fun ((observed : Chat_operation_store.restart_native_call), _) ->
         if keep observed
         then Some (`String (Operation_id.to_string observed.operation.operation_id))
         else None)
      observations
  in
  let requeued = ids (fun observed -> not (interrupted_here observed)) in
  let failed = ids interrupted_here in
  let unreadable =
    List.length (List.filter (fun (_, terminal) -> Result.is_error terminal) observations)
  in
  Log.Keeper.emit Log.Info ~keeper_name
    ~details:
      (`Assoc
         [ "event_kind", `String "keeper_restart_settlement"
         ; "requeued", `List requeued
         ; "failed", `List failed
         ; "unreadable_journals", `Int unreadable
         ])
    (Printf.sprintf
       "restart settlement requeued %d and failed %d chat operation(s) holding an active native call; %d journal(s) unreadable"
       (List.length requeued) (List.length failed) unreadable)
;;

(* A command can commit before it fails, so its releases are taken
   whatever it returns. *)
let finish_operation_command t result =
  release_committed_checkpoints ~keeper_name:t.keeper_name ~session_root:t.session_root
    t.operation_store;
  match result with
  | Error error -> Error (record_operation_error t error)
  | Ok value ->
    (match read_current_projection t t.operation_store ~now:(t.now ()) with
     | Error error -> Error (record_operation_error t error)
     | Ok projection ->
       publish_operation_projection t projection;
       Keeper_waiting_inventory_broadcast.changed
         ~base_path:t.base_path
         ~keeper_name:t.keeper_name
         ~source:Keeper_waiting_inventory_broadcast.Chat_operation;
       Ok (value, projection))
;;

(* A command re-examines the fence before it touches the store, so a
   submission is never refused with a stale detail (msx-retro-mania,
   2026-09-14 16:45 KST). An availability fault is retried here while no
   child holds the handle; the other faults stay fenced. The Owner also
   retries an availability fence on its own wake ([store_recovery_retry_sec]),
   since a client waiting for the lift sends no command (#36205). *)
let run_operation_command t ~label f =
  match recover_operation_availability t with
  | Error error -> Error error
  | Ok () -> finish_operation_command t (run_operation_store ~label f)
;;

(* A read must not be what discovers a closed handle. [recover_operation_availability]
   closes before it reopens, so a reopen that fails leaves this field naming a
   closed database; every command is guarded, so the read then fails with
   "database handle is closed". That string is the closure, not the cause, and
   [retain_operation_fault] lets a new availability failure replace an older
   one -- so the reopen's real reason (the file gone, permission withdrawn, the
   disk full) was overwritten by its own consequence the first time a dashboard
   read or a TUI refresh read the store. The operator was left with a sentence
   that says only that the handle is shut.

   These reads run while the fence is up -- unlike a child, which
   [start_next_turn] holds back -- so they are the ones that reach it.
   The recorded fault is returned instead, and the handle is left alone; the
   command path reopens it under its own guard. *)
let run_operation_read t ~label f =
  match !(t.operation_error) with
  | Some fault when not (Chat_operation_store.is_open t.operation_store) ->
    Error (Store_fenced (operation_fault_detail fault))
  | Some _ | None ->
    run_operation_store ~label f
    |> Result.map_error (record_operation_error t)
;;

(* Only the Owner claims or defers work. Read both sides in one drain step
   so a running execution cannot slip back behind a queue cursor. A frozen
   batch shares one settlement, including after a retry. *)
let stop_targets t ~matches =
  let open Result.Syntax in
  let* () = recover_operation_availability t in
  run_operation_read t ~label:"select shared chat executions to stop" (fun () ->
    let store = t.operation_store in
    let accepts (operation : Chat_operation.t) = matches operation.source in
    let shared_target operation_id =
      let* members = Chat_operation_store.batch_operations store ~operation_id in
      match members with
      | [] -> Error (Chat_operation_store.Integrity_error "empty chat execution")
      | _ :: _ -> Ok (List.for_all accepts members)
    in
    let rec collect found = function
      | [] -> Ok found
      | (operation : Chat_operation.t) :: rest ->
        let* target =
          match operation.batch_membership with
          | None -> Ok (accepts operation)
          | Some _ -> shared_target operation.operation_id
        in
        collect (if target then operation.operation_id :: found else found) rest
    in
    let rec queued after_sequence found =
      let* page = Chat_operation_store.list_queued store ~after_sequence ~limit:100 in
      let* found = collect found page in
      match List.rev page with
      | [] -> Ok (List.rev found)
      | last :: _ -> queued (Some last.sequence) found
    in
    let* queued = queued None [] in
    let* inventory = Chat_operation_store.inventory store in
    match inventory.running_operation_id with
    | None -> Ok (queued, None)
    | Some id ->
      let* target = shared_target id in
      Ok (queued, if target then Some id else None))
;;

let stop_effect authorize action =
  match authorize () with
  | Ok true -> Result.map (fun result -> Performed result) (action ())
  | Ok false -> Ok Permission_lost
  | Error detail -> Ok (Permission_uncertain detail)
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Ok (Permission_uncertain (Printexc.to_string exn))
;;

let send_interrupt interrupt =
  try interrupt (); Ok () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)
;;

let signal_interrupt interrupt =
  match send_interrupt interrupt with
  | Ok () -> Operation_interrupt_signalled
  | Error detail -> Operation_interrupt_failed detail
;;

let invalidate_chat_control t =
  Atomic.set t.chat_control_token (Random_id.uuid_v7 ());
  Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name
;;

let persist_turn t ~operation_id ~source ~input =
  let open Result.Syntax in
  let* admission, projection = run_operation_command t ~label:"submit Keeper chat operation" (fun () ->
    Chat_operation_store.submit t.operation_store ~now:(t.now ()) ~operation_id ~source ~input) in
  let operation, existing = match admission with
    | Chat_operation_store.Accepted operation -> operation, false
    | Existing operation -> operation, true in
  Ok {operation; existing; queued_count = projection.queued_count}
;;

(* Both stores have a single intake writer, this mailbox. Neither the
   journal lookup nor the commit calls back into the Owner. *)
let submit_channel t ~operation_id ~source ~input origin =
  let open Result.Syntax in
  let native,offer = match origin with
    | `Native offer -> true,offer
    | `Ordinary -> false,None in
  let* () = recover_operation_availability t in
  let busy = busy t in
  let* route = run_operation_read t ~label:"locate original channel operation" (fun () ->
    Keeper_fork_admission.choose ~base_path:t.base_path ~keeper:t.keeper_name
      ~busy ~offer ~operation_id ~source ~input t.operation_store) in
  match route with
  | Journal_fault detail -> Error (Store_fenced detail)
  | Queue scoped ->
    let operation_id = Keeper_fork_laws.new_turn_key native operation_id scoped in
    let* accepted = persist_turn t ~operation_id ~source ~input in
    Ok (Ordinary_turn accepted)
  | Existing operation ->
    Ok (Ordinary_turn {operation; existing=true; queued_count=(operation_projection t).queued_count})
  | Reuse receipt -> Ok (Channel_fork receipt)
  | Start candidate ->
    let* receipt = Keeper_fork_admission.submit ~base_path:t.base_path ~meta:(projection t).meta candidate
      |> Result.map_error owner_error_of_operation_error in
    Ok (Channel_fork receipt)
;;

let submit_turn t ~operation_id ~source ~input =
  if not (Keeper_fork_dialogue.is_channel_operation (Operation_id.to_string operation_id)) then
    persist_turn t ~operation_id ~source ~input
  else
    (* A generic producer must get an operation with its own exact id.
       Only the native connector can acknowledge an earlier Slack alias. *)
    match submit_channel t ~operation_id ~source ~input `Ordinary with
    | Ok (Ordinary_turn acceptance) when Operation_id.equal acceptance.operation.operation_id operation_id ->
      Ok acceptance
    | Ok (Ordinary_turn _ | Channel_fork _) ->
      Error (Operation_rejected (Chat_operation_store.Idempotency_conflict operation_id))
    | Error _ as error -> error
;;

let prepare_direct_input_wait t ~trace_id ~operation_id ~request =
  let open Result.Syntax in
  let invalid detail = Error (Chat_operation_store.Invalid_input detail) in
  let* operation = Chat_operation_store.get t.operation_store operation_id in
  let* operation = match operation with
    | Some operation -> Ok operation
    | None -> Error (Chat_operation_store.Unknown_operation operation_id) in
  let* native = Chat_operation_store.direct_native_call t.operation_store ~operation_id in
  let* call = match native with
    | Keeper_native_call.Terminal_unacknowledged (call,{Agent_core.Agent.recovery=Retire;_}) -> Ok call
    | Keeper_native_call.No_native_call | Active _
    | Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Operator_repair_required Effect_outcome_unknown;_}) ->
      Error Chat_operation_store.Native_call_unsettled in
  let* observation = Chat_operation_store.input_checkpoint t.operation_store ~trace_id in
  let* reference = match observation with
    | Chat_operation_store.Input_observed reference
        when Keeper_id.Trace_id.equal reference.trace_id trace_id
          && Keeper_checkpoint_ref.equal call.checkpoint reference -> Ok reference
    | Input_observed _ | Input_unobserved | Prior_input_unavailable ->
      invalid "direct input wait no longer names the original owned native checkpoint" in
  let session_dir = Filename.concat t.session_root (Keeper_id.Trace_id.to_string trace_id) in
  let* snapshot = Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir ~reference
    |> Result.map_error (fun error -> Chat_operation_store.Invalid_input (match error with
      | Keeper_checkpoint_store.Source_unavailable error -> Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error
      | Source_changed _ -> "owned input retained bytes changed"
      | Candidate_identity_invalid error -> Keeper_checkpoint_store.checkpoint_identity_error_to_string error
      | Candidate_session_mismatch _ -> "owned input retained trace changed"
      | Candidate_turn_regressed _ -> "owned input retained turn changed"
      | Candidate_unencodable error -> Agent_core.Error.to_string error
      | Candidate_content_mismatch _ -> "owned input retained content changed"
      | Candidate_not_after_base _ -> "owned input retained tail is not after its base"
      | Objects_not_installed error -> Keeper_checkpoint_object_store.write_error_to_string error
      | Commit_not_installed _ -> "owned input retained installation is unconfirmed")) in
  let checkpoint = Keeper_checkpoint_store.exact_snapshot_checkpoint snapshot in
  let* frame = Keeper_repetition_context.load checkpoint.context
    |> Result.map_error (fun error -> Chat_operation_store.Invalid_input (Keeper_repetition_snapshot.error_to_string error)) in
  let* () = match Keeper_repetition_snapshot.active frame with
    | Some scope when Keeper_execution_scope_id.equal scope
        (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
    | Some _ | None -> invalid "owned input checkpoint does not retain its original operation scope" in
  let* pending = match checkpoint.pending_input with
    | Some pending -> Ok pending
    | None -> invalid "owned input checkpoint has no pending request" in
  let* () =
    if Keeper_semantic_execution.equal_pending_input pending {pending with request}
    then Ok ()
    else invalid "visible input request differs from its original retained waiting request" in
  (* pending.run_id is the lifecycle invocation, not the native locator run ID.
     Their binding is the original child's published, retired exact checkpoint. *)
  let* waiting = Keeper_semantic_execution.input_wait
      ~checkpoint:(Keeper_checkpoint_store.exact_snapshot_reference snapshot) ~pending
    |> Result.map_error (fun detail -> Chat_operation_store.Invalid_input detail) in
  Ok (operation,waiting)
;;

let reject_if_stopping state f =
  if (Keeper_owner_reducer.projection state).stopping then Error Owner_stopping else f ()
;;

let turn_admission_open state =
  match (Keeper_owner_reducer.projection state).meta with
  | Some meta -> not meta.Keeper_meta_contract.paused
  | None -> false
;;

let reject_if_shutdown shutdown_operation_id f =
  match shutdown_operation_id with
  | Some _ -> Error Owner_stopping
  | None -> f ()
;;

let shutdown_reservation t operation_id =
  { operation_id; in_flight = Atomic.get t.turn_in_flight }
;;

let start_impl
      ~on_bulkhead_fault
      ~sw
      ~base_path
      ~store
      ~operation_store_path
      ~session_root
      ~now
      ~operation_runner
      ~keeper_name
      ~initial_meta
  =
  let admission_root = Keeper_registry_types.Registry_base_path.of_input_exn base_path in
  match Keeper_owner_reducer.create ~keeper_name initial_meta with
  | Error error -> Error (Reducer_rejected error)
  | Ok initial_state ->
  let operation_store_result =
    run_operation_store ~label:"open Keeper chat operation store" (fun () ->
      Chat_operation_store.open_or_create ~path:operation_store_path)
    |> Result.map_error owner_error_of_operation_error
  in
  (match operation_store_result with
   | Error _ as error -> error
   | Ok operation_store ->
  let startup_result =
    let startup_now = now () in
    match
      run_operation_store ~label:"settle Keeper chat operations after restart" (fun () ->
        Chat_operation_store.settle_running_without_executor_with_journal_terminal
          ~observations:[]
          ~cause:Chat_operation_store.After_process_restart operation_store ~now:startup_now)
      |> Result.map_error owner_error_of_operation_error
    with
    | Error _ as error -> error
    | Ok interrupted ->
      (* [interrupted_count] in the inventory is cumulative, so it cannot answer
         "did this restart cut anything off". That is the question asked right
         after a bad swap, and the number is only available here. *)
      (match interrupted with
       | [] -> ()
       | _ :: _ ->
         Log.Keeper.routine
           ~keeper_name
           "restart interrupted %d running chat operation(s)"
           (List.length interrupted));
      Result.bind
        (read_operation_projection ~meta:(Keeper_owner_reducer.projection initial_state).meta
           ~base_path ~keeper:keeper_name operation_store ~now:startup_now
         |> Result.map_error owner_error_of_operation_error)
        (fun projection ->
        run_operation_store ~label:"read restart recovery operations" (fun () ->
          let open Result.Syntax in
          let* recovery = Chat_operation_store.list_failed operation_store in
          let* pending = Chat_operation_store.running_native_calls operation_store in
          let* inherited = Chat_operation_store.active_native_calls operation_store in
          Ok (recovery, pending, inherited))
        |> Result.map_error owner_error_of_operation_error
        |> Result.map (fun (recovery, pending, inherited) ->
          projection, recovery, pending, inherited, interrupted))
  in
  (match startup_result with
   | Error _ as error ->
     (* See startup failure path: preserve the original error; close is best-effort. *)
     ignore (Chat_operation_store.close operation_store : (unit, _) result);
     error
   | Ok (initial_operation_projection, failed_at_start, pending_restart_calls, inherited_calls,
         interrupted_at_start) ->
  project_interrupted_at_start ~operation_runner ~keeper_name operation_store
    interrupted_at_start;
  let closed_p, resolve_closed = Eio.Promise.create () in
  let t =
    { keeper_name
    ; base_path
    ; admission_root
    ; mailbox = Eio.Stream.create mailbox_capacity
    ; projection = Atomic.make (Keeper_owner_reducer.projection initial_state)
    ; chat_control_token = Atomic.make (Random_id.uuid_v7 ())
    ; operation_projection =
        Atomic.make initial_operation_projection
    ; turn_in_flight = Atomic.make None
    ; shutdown_operation_id = Atomic.make None
    ; operation_store
    ; session_root
    ; now
    ; closed = Atomic.make false
    ; closed_p
    ; metadata_error = ref None
    ; meta_write_unsettled = Atomic.make false
    ; operation_error = ref None
    ; child_cancel = Atomic.make None
    ; autonomous_offers = Atomic.make 0
    ; stopping_waiters = ref []
    ; shutdown_idle_waiters = ref []
    ; operation_runner
    ; pending_restart_calls = ref pending_restart_calls
    ; inherited_calls =
        ref (List.fold_left
               (fun calls (call : Keeper_native_call.t) ->
                  Call_id_set.add call.Keeper_native_call.call_id calls)
               Call_id_set.empty inherited_calls)
    ; writer_exited_calls = ref Call_id_set.empty
    ; failed_at_start
    }
  in
  (* [closed_p] is what a caller of {!request} waits on to learn that no
     answer is coming. It used to be set here only, on switch release — and a
     switch releases when its fibers finish, which the caller is one of. A
     cancelled drain therefore left every in-flight request waiting on a
     promise nobody would resolve, inside the [Cancel.protect] that
     with_durable_lock puts around a persistence transaction, holding the
     keeper manifest lock, the runtime.toml lock and the lifecycle key lock
     for as long as the process ran (#33200). The drain now says so when it
     leaves its loop, which is the moment the owner stops answering. *)
  (* [exchange] is the once-guard: exactly one caller sees [false], and only
     that one resolves. Both the drain exit and on_release call this, in
     whichever order the teardown takes. *)
  let mark_no_longer_answering () =
    if not (Atomic.exchange t.closed true)
    then Eio.Promise.resolve resolve_closed ()
  in
  (* Per-Keeper [Eio.Switch] bulkhead (#53995): every turn fiber, retry timer,
     and drain loop for this Keeper runs strictly inside [keeper_sw], NEVER on
     the parent server switch [sw] ([pool.sw]). An unexpected fault inside this
     Keeper tears down only [keeper_sw], closes only this Keeper's operation
     store, marks only this Keeper closed, and notifies [on_bulkhead_fault],
     leaving the MASC server and all sibling Keepers unaffected. Only parent
     cancellation (server shutdown) propagates out of the supervisor daemon. *)
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let run_keeper_bulkhead () =
      Eio.Switch.run (fun keeper_sw ->
  (* Live witnesses are owned by this actor and tied to the exact durable
     retry. Restart loses the witness, never treating lost provider evidence
     as recovery; the persisted deadline still schedules its wake. *)
  let retry_waits = ref [] in
  let cooling_wake : cooling_retry_wake option ref = ref None in
  let revalidate_retry_waits ?claim_at () =
    let open Result.Syntax in
    let module Admission = Keeper_receipt_wait_state_laws.Admission in
    let now = match claim_at with Some at -> at | None -> t.now () in
    let future witness =
      match claim_at, witness.retry.not_before with
      | Some _, Some deadline -> deadline > now
      | _ -> false in
    let rec collect retained updates = function
      | [] -> Ok (retained, updates)
      | ((_, prior, None) as entry) :: rest when future prior ->
        collect (entry :: retained) updates rest
      | (operation_id, prior, proposed) :: rest ->
        (* After a lost acknowledgement, read before skipping a future
           deadline. Compare the whole record including scheduling time. *)
        let* current = run_operation_read t ~label:"read direct retry wait witness"
          (fun () -> Chat_operation_store.direct_runtime_retry t.operation_store ~operation_id) in
        let chosen =
          match Admission.witness ( = ) prior.retry
              (Option.map (fun w -> w.retry) proposed) current with
          | Discard -> None
          | Prior -> Some prior
          | Replacement ->
            (match proposed with
             | Some next when Option.is_some next.retry.not_before -> Some next
             | Some _ | None -> None) in
        (match chosen with
         | None -> collect retained updates rest
         | Some witness ->
           let keep () = collect ((operation_id, witness, None) :: retained) updates rest in
           if future witness then keep ()
           else
             match witness.revalidate ~now ~observed:witness.retry with
             | Error detail ->
               Log.Keeper.warn "keeper_owner: retry wait revalidation failed keeper=%s error=%s"
                 keeper_name detail;
               keep ()
             | Ok Keep_retry_wait -> keep ()
             | Ok (Update_retry_wait {replacement; next_wait}) ->
               let next = {retry=replacement; revalidate=next_wait} in
               collect retained ((operation_id, witness, next) :: updates) rest)
    in
    let* retained, updates = collect [] [] !retry_waits in
    match updates with
    | [] -> retry_waits := List.rev retained; Ok false
    | _ ->
      (* The store orders all releases together with due input restarts.
         Only keep one old/new pair per operation on an uncertain commit. *)
      match run_operation_command t ~label:"update direct retry dependency waits"
        (fun () -> Chat_operation_store.update_direct_runtime_retry_waits
          t.operation_store ~now
          (List.map (fun (id, old, next) -> id, old.retry, next.retry) updates)) with
      | Error error ->
        retry_waits := List.fold_left (fun acc (id, old, next) ->
          (id, old, Some next) :: acc) (List.rev retained) updates;
        Error error
      | Ok (changed, _) ->
        let module Changed = Set.Make (String) in
        let ids = Changed.of_list (List.map Operation_id.to_string changed) in
        retry_waits := List.fold_left (fun acc (id, _, next) ->
          if Changed.mem (Operation_id.to_string id) ids && Option.is_some next.retry.not_before
          then (id, next, None) :: acc else acc) (List.rev retained) updates;
        Ok (not (Changed.is_empty ids))
  in
  (* Keep the earliest armed wake per owner. Use the existing observation interval
     to recheck live dispatch/rest dependencies while a retry is cooling.
     This observes evidence only; the store still enforces not_before unless
     an exact witness authorizes a durable release. *)
  let schedule_cooling_retry_wake ~delay =
    match Eio_context.get_clock_opt () with
       | None ->
         Log.Keeper.warn "keeper_owner: no clock to re-arm cooling retry wake keeper=%s" keeper_name
       | Some clock ->
         let at = Eio.Time.now clock +. delay in
         match !cooling_wake with
         | Some pending when pending.at <= at -> ()
         | previous ->
         let superseded, supersede = Eio.Promise.create () in
         let wake = { at; superseded; supersede } in
         cooling_wake := Some wake;
         (* Physical identity names this private reservation, not a timestamp:
            a superseded fiber must never clear its replacement's wake. *)
         let clear_current () =
           match !cooling_wake with
           | Some current when current == wake -> cooling_wake := None; true
           | Some _ | None -> false
         in
         (match previous with
          | None -> ()
          | Some previous -> Eio.Promise.resolve previous.supersede ());
         (try
            Eio.Fiber.fork_daemon ~sw:keeper_sw (fun () ->
              (try
                 match Eio.Fiber.first
                   (fun () -> Eio.Time.sleep_until clock wake.at; `Due)
                   (fun () -> Eio.Promise.await wake.superseded; `Superseded)
                 with
                 | `Due -> if clear_current () then notify t Observe_runtime_retry_waits
                 | `Superseded -> ()
               with
               | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
               | exn ->
                 ignore (clear_current ());
                 Log.Keeper.warn "keeper_owner: cooling retry wake fiber failed keeper=%s error=%s"
                   keeper_name (Printexc.to_string exn));
              `Stop_daemon)
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
            ignore (clear_current ());
            Log.Keeper.warn "keeper_owner: cooling retry wake not scheduled keeper=%s error=%s"
              keeper_name (Printexc.to_string exn))
  in
  let rearm_cooling_retry_wake () =
    match (Atomic.get t.operation_projection).next_runtime_retry_wake with
    | None -> ()
    | Some not_before ->
      schedule_cooling_retry_wake
        ~delay:(Float.min (Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ())
          (Float.max 0.0 (not_before -. t.now ())))
  in
  let queue_cutoff () =
    let open Result.Syntax in
    let* () = recover_operation_availability t in
    let now = t.now () in
    let* changed = revalidate_retry_waits ~claim_at:now () in
    if changed then rearm_cooling_retry_wake ();
    Ok now
  in
  (* While an availability fence is up, the Owner itself owns its recovery:
     the cooling-retry wake runs [Observe_runtime_retry_waits], which retries
     the fence first and publishes the lift. An integrity fence is not
     retried in process, and no fence needs no recovery. *)
  let arm_store_recovery_wake () =
    match !(t.operation_error) with
    | Some (Operation_availability_failure _) ->
      schedule_cooling_retry_wake ~delay:store_recovery_retry_sec
    | Some (Operation_integrity_failure _) | None -> ()
  in
  let retry_cooling_observation () =
    (* The cached deadline may already have passed, or a failed projection
       may have lost it. A failed observation retains a positive retry wake
       without interpreting either condition as dispatch permission. A
       failure that left an availability fence up retries at the recovery
       cadence instead, since the next observation starts by retrying it. *)
    match !(t.operation_error) with
    | Some (Operation_availability_failure _) -> arm_store_recovery_wake ()
    | Some (Operation_integrity_failure _) | None ->
      schedule_cooling_retry_wake ~delay:(Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ())
  in
  (* A transient (non-throttle) failure defers with no cooling time: the
     continuation is immediately claimable again, but the Owner never polls
     on its own, so the retry waits for whatever ambient wake happens to
     arrive next. On 2026-09-12 the live msx-retro-mania chat showed what
     that costs: a glm-5.3 connection reset made each failed attempt wait
     out the ambient scheduled wakes (~9 minutes apart), and one chat
     operation burned 45-77 minutes in that loop before the provider
     recovered. This short-fused wake closes that gap for the defer that
     just happened.

     The fuse is deliberately nonzero: a zero-delay wake would turn a dead
     provider into a tight re-claim loop (the throttle classes carry real
     backoff; a network-class failure has none). 20 seconds bounds a
     persistent outage to three re-claims per minute while cutting the
     transient-failure recovery from one ambient-wake interval to seconds.
     One sleeper arms per defer, so concurrent deferring operations each
     carry their own fuse; every resulting drain is a cheap claim attempt. *)
  let transient_retry_wake_sec = 20.0 in
  let rearm_transient_retry_wake () =
    match Eio_context.get_clock_opt () with
    | None ->
      Log.Keeper.warn
        "keeper_owner: no clock to re-arm transient retry wake keeper=%s"
        keeper_name
    | Some clock ->
      (try
         Eio.Fiber.fork_daemon ~sw:keeper_sw (fun () ->
           (try
              Eio.Time.sleep clock transient_retry_wake_sec;
              (* fire-and-forget: the sleeper exists only to deliver the wake; if the owner has closed by then there is nothing to wake. *)
              notify t Wake_operation_drain
            with
            | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
            | exn ->
              Log.Keeper.warn
                "keeper_owner: transient retry wake fiber failed keeper=%s error=%s"
                keeper_name
                (Printexc.to_string exn));
           `Stop_daemon)
       with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Keeper.warn
           "keeper_owner: transient retry wake not scheduled keeper=%s error=%s"
           keeper_name
           (Printexc.to_string exn))
  in
  Eio.Switch.on_release keeper_sw (fun () ->
    mark_no_longer_answering ();
    let projection = Atomic.get t.projection in
    Atomic.set t.projection { projection with stopping = true };
    match Chat_operation_store.close t.operation_store with
    | Ok () -> ()
    | Error error ->
      Log.Keeper.error
        "keeper_owner: operation store close failed keeper=%s error=%s"
        keeper_name
        (Chat_operation_store.error_to_string error));
    (* Only an exact child request carrying the positive preparation marker
       can retry a failed wait write during that child's settlement. *)
    let unpersisted_preparation_wait : preparation_wait_intent option ref = ref None in
    (* A deferred child can still publish the turn's last frames after its
       operation goes back to the queue. Do not commit cancellation while
       that same execution can still write: replay and the heartbeat both
       derive the run's end from the committed operation. *)
    let publishing_chat_operation = ref None in
    (* Only the mailbox drain writes the publishing identity. A callback
       cannot take another row after deferral, during child teardown, or
       from the next executor, even if the old closure is still reachable. *)
    let chat_claim_open = Atomic.make false in
    let close_chat_claim () = Atomic.set chat_claim_open false in
    let may_claim caller =
      let module Permit = Keeper_scheduling_laws.Permit in
      let slot =
        match Atomic.get t.turn_in_flight with
        | None -> Permit.Free
        | Some {lane = Chat_operation; interrupt_token; _} ->
          Permit.during interrupt_token (Atomic.get chat_claim_open)
            (Option.is_some !publishing_chat_operation)
        | Some {lane = (Autonomous | Maintenance); _} -> Permit.Busy in
      Permit.access Keeper_interrupt_token.equal slot caller
    in
    let cancels_after_child : (unit -> unit) list ref = ref [] in
    let after_child finish = cancels_after_child := finish :: !cancels_after_child in
    let commit_cancel operation_id () =
      Chat_operation_store.cancel_queued t.operation_store ~now:(t.now ()) ~operation_id
    in
    let cancel_queued operation_id =
      let response =
        run_operation_command t ~label:"cancel queued Keeper chat operation" (commit_cancel operation_id)
        |> Result.map fst
      in
      (match response with
       | Ok _ -> project_queued_cancellation t operation_id
       | Error _ -> ());
      response
    in
    let stop_queued ~authorize operation_id =
      (* Check on the store worker, after recovery and worker handoff. A
         refused check commits nothing and publishes no inventory change. *)
      let open Result.Syntax in
      let* () = recover_operation_availability t in
      match run_operation_store ~label:"stop queued chat execution" (fun () ->
        stop_effect authorize (commit_cancel operation_id)) with
      | Ok (Permission_lost | Permission_uncertain _ as refusal) -> Ok refusal
      | (Ok (Performed _) | Error _) as result ->
        let* action, _ = finish_operation_command t result in
        project_queued_cancellation t operation_id;
        Ok action
    in
    let finish_stop ~authorize ~interrupted ~cancelled operation_id =
      let open Result.Syntax in
      let* operation = run_operation_read t ~label:"check chat execution after stop" (fun () ->
        Chat_operation_store.get t.operation_store operation_id) in
      let stopped cancelled = Stopped_operations { interrupted; cancelled } in
      match operation with
      | Some { Chat_operation.state = Queued; _ } ->
        let* action = stop_queued ~authorize operation_id in
        Ok (match action with
          | Performed _ -> stopped (cancelled + 1)
          | Permission_lost -> stopped cancelled
          | Permission_uncertain detail -> Stop_unconfirmed detail)
      | Some { state = Succeeded _ | Failed _ | Cancelled _; _ } -> Ok (stopped cancelled)
      | Some { state = Running _; _ } | None ->
        Ok (Stop_unconfirmed "chat execution did not settle after stop")
    in
    let await_publisher ~authorize ~interrupted ~cancelled operation_id =
      let result, resolve = Eio.Promise.create () in
      after_child (fun () ->
        Eio.Promise.resolve resolve (finish_stop ~authorize ~interrupted ~cancelled operation_id));
      After_child (result, t.closed_p)
    in
    let stop_matching_operations ~matches ~authorize ~exact_interrupt =
      let open Result.Syntax in
      let* queued, running = stop_targets t ~matches in
      let stopped cancelled = Decided (Stopped_operations { interrupted = false; cancelled }) in
      let uncertain detail = Decided (Stop_unconfirmed detail) in
      let publishing id = Option.equal Operation_id.equal !publishing_chat_operation (Some id) in
      let stop_running cancelled id =
        let* current = exact_interrupt (Direct_operation id) in
        match current with
        | Interrupt_now interrupt when publishing id ->
          (match stop_effect authorize (fun () -> send_interrupt interrupt) with
           | Ok (Performed ()) ->
             invalidate_chat_control t;
             Ok (await_publisher ~authorize ~interrupted:true ~cancelled id)
           | Ok Permission_lost -> Ok (stopped cancelled)
           | Ok (Permission_uncertain detail) | Error detail -> Ok (uncertain detail))
        | Interrupt_settling when publishing id ->
          Ok (await_publisher ~authorize ~interrupted:false ~cancelled id)
        | Interrupt_not_current | Interrupt_maintenance_running
        | Interrupt_held_by_autonomous_turn | Interrupt_now _ | Interrupt_settling ->
          Ok (uncertain "running chat execution has no matching publisher")
      in
      (* A publishing child can already have committed its deferral. It
         still owns the slot and is the only possible deferred cancel. *)
      let rec cancel cancelled deferred = function
        | [] ->
          (match running, deferred with
           | Some id, None -> stop_running cancelled id
           | None, Some id -> Ok (await_publisher ~authorize ~interrupted:false ~cancelled id)
           | None, None -> Ok (stopped cancelled)
           | Some _, Some _ -> Ok (uncertain "conflicting chat execution owners"))
        | id :: rest when publishing id -> cancel cancelled (Some id) rest
        | id :: rest ->
          let* action = stop_queued ~authorize id in
          match action with
          | Performed _ -> cancel (cancelled + 1) deferred rest
          | Permission_lost -> Ok (stopped cancelled)
          | Permission_uncertain detail -> Ok (uncertain detail)
      in
      cancel 0 None queued
    in
    let waits_for_publishing_child operation_id =
      match !publishing_chat_operation with
      | None -> Ok false
      | Some child_operation_id ->
        run_operation_read t ~label:"read queue cancellation target" (fun () ->
          Chat_operation_store.get t.operation_store operation_id)
        |> Result.map (function
          | Some { Chat_operation.state = Queued; batch_membership; _ } ->
            let execution_id =
              match batch_membership with
              | Some membership -> membership.execution_id
              | None -> operation_id
            in
            Operation_id.equal child_operation_id execution_id
          | Some { state = Running _ | Succeeded _ | Failed _ | Cancelled _; _ }
          | None -> false)
    in
    let fail_running_operation ~operation_id ~kind ~detail ~outcome_ref =
      run_operation_command t ~label:"fail running Keeper chat operation" (fun () ->
        Chat_operation_store.fail_running
          t.operation_store
          ~now:(t.now ())
          ~operation_id
          ~kind
          ~detail
          ~outcome_ref)
      |> Result.map (fun _ -> ())
    in
    (* A child can end while its native call is still Active. Core reports the
       terminal disposition itself, but not when the call is cancelled out from
       under it, and an Active call refuses every settlement. Reading the
       durable state decides: no call, or a call that already has a
       disposition, settles as before (an unknown-effect receipt can fail the
       operation but never complete it). For an Active call,
       [active_native_call_policy] says whether to leave it for the next
       process to resume or to close it. Closing records the conservative
       disposition: cancelled, with an operator repair required for the
       unknown effect, because the Owner cannot prove from here that no tool
       attempt is unsettled. *)
    let settle_native_call ~operation_id ~policy =
      run_operation_command t ~label:"close active native call" (fun () ->
        let open Result.Syntax in
        let* native_call =
          Chat_operation_store.direct_native_call t.operation_store ~operation_id
        in
        match native_call with
        | Keeper_native_call.No_native_call -> Ok Native_call_settleable
        | Keeper_native_call.Terminal_unacknowledged (_, disposition) ->
          (match disposition.Agent_core.Agent.recovery with
           | Agent_core.Agent.Retire -> Ok Native_call_settleable
           | Agent_core.Agent.Operator_repair_required
               Agent_core.Agent.Effect_outcome_unknown -> Ok Native_call_effect_unknown)
        | Keeper_native_call.Active call ->
          (match policy with
           | Leave_active_call_for_restart -> Ok Native_call_left_for_restart_recovery
           | Close_active_call ->
             let* operation = Chat_operation_store.get t.operation_store operation_id in
             let* operation =
               match operation with
               | Some operation -> Ok operation
               | None -> Error (Chat_operation_store.Unknown_operation operation_id)
             in
             let* () =
               Chat_operation_store.update_direct_native_call
                 t.operation_store
                 ~now:(t.now ())
                 ~operation_id
                 ~execution_digest:operation.Chat_operation.execution_digest
                 (Keeper_native_call.Terminal
                    { call_id = call.Keeper_native_call.call_id
                    ; disposition = Keeper_native_call.unknown_effect_disposition
                    })
             in
             Ok Native_call_closed_without_disposition))
      |> Result.map fst
    in
    let finish_operation_child claimed_operation_id execution ~ended =
      let preparation_wait = !unpersisted_preparation_wait in
      unpersisted_preparation_wait := None;
      let policy () =
        active_native_call_policy
          ~owner_stopping:(Atomic.get t.projection).Keeper_owner_reducer.stopping
          ~ended
          execution
      in
      match claimed_operation_id, execution with
      | None, _ -> Ok ()
      | Some operation_id, Operation_deferred ->
        run_operation_read t ~label:"confirm deferred Keeper chat operation" (fun () ->
          match Chat_operation_store.get t.operation_store operation_id with
          | Error error -> Error error
          | Ok None -> Error (Chat_operation_store.Unknown_operation operation_id)
          | Ok (Some operation) ->
            (match operation.state with
             | Chat_operation.Queued ->
               (* The first continuation this deferred operation still has,
                  probed in a fixed order. Each probe drops its payload — the
                  arm only asks whether any continuation exists, and the
                  Integrity_error names the case where none does. *)
               (* [Option.map] inside [Result.map]: the probe must keep the
                  Some/None distinction of the read — mapping the payload to
                  a bare value here would let an absent continuation pass as
                  present and make the Integrity_error below unreachable. *)
               let probe read () =
                 Result.map (Option.map (fun _ -> ())) (read ~operation_id)
               in
               let rec first_present = function
                 | [] ->
                   Error
                     (Chat_operation_store.Integrity_error
                        "deferred operation has no continuation")
                 | probe :: rest ->
                   (match probe () with
                    | Ok (Some ()) -> Ok ()
                    | Ok None -> first_present rest
                    | Error error -> Error error)
               in
               first_present
                 [ probe (Chat_operation_store.direct_checkpoint t.operation_store)
                 ; probe (Chat_operation_store.direct_runtime_retry t.operation_store)
                 ; probe (Chat_operation_store.direct_gate_state t.operation_store)
                 ; probe (Chat_operation_store.direct_gate_binding t.operation_store)
                 ; probe (Chat_operation_store.direct_input_wait t.operation_store)
                 ; probe (Chat_operation_store.direct_input_restart t.operation_store)
                 ]
             | Chat_operation.Cancelled _ -> Ok ()
             | Chat_operation.Running _ | Chat_operation.Succeeded _ | Chat_operation.Failed _ ->
               Error (Chat_operation_store.Integrity_error "deferred operation is not queued")))
      | Some operation_id, Operation_succeeded { outcome_ref } ->
        Result.bind (settle_native_call ~operation_id ~policy:(policy ())) (function
          | Native_call_left_for_restart_recovery ->
            (* Not an error: the runner ended without settling the native
               call, so the row stays Running and holds its queue slot until
               a restart resumes it. Say so instead of stopping quietly. *)
            Log.Keeper.warn ~keeper_name:t.keeper_name
              "keeper_owner: operation %s left Running with an active native call after a reported success; restart will resume it"
              (Chat_operation.Operation_id.to_string operation_id);
            Ok ()
          | Native_call_settleable ->
            let completed_at = t.now () in
            run_operation_command t ~label:"succeed running Keeper chat operation" (fun () ->
              Chat_operation_store.succeed_running
                t.operation_store
                ~now:completed_at
                ~operation_id
                ~outcome_ref)
            |> Result.map (fun _ ->
                 match Atomic.get t.turn_in_flight with
                 | Some { lane = Chat_operation; started_at; _ } ->
                   let elapsed_ms = int_of_float (Float.max 0.0 (completed_at -. started_at) *. 1000.0) in
                   Keeper_turn_broadcast.succeeded
                     ~keeper_name:t.keeper_name ~elapsed_ms
                 | Some { lane = Maintenance | Autonomous; _ } | None -> ())
          | Native_call_effect_unknown | Native_call_closed_without_disposition ->
            (* The turn reported success, but its native call has an unknown
               effect. That cannot complete, so the claimed success is not
               recorded. *)
            fail_running_operation ~operation_id ~kind:Chat_operation.Turn_invariant
              ~detail:native_call_unknown_effect_success_detail
              ~outcome_ref:(Some outcome_ref))
      | Some operation_id, Operation_failed { kind; detail; outcome_ref; _ } ->
        let preparation = match preparation_wait with
          | None -> Ok None
          | Some intent ->
            (match Atomic.get t.turn_in_flight with
             | Some {lane=Chat_operation;interrupt_token;_}
                 when Operation_id.equal intent.preparation_operation operation_id
                   && Keeper_interrupt_token.equal intent.preparation_child interrupt_token ->
               (match Keeper_internal_error.guidance_preparation_failure intent.preparation_failure with
                | Some detail ->
                  run_operation_store ~label:"retain failed official preparation" (fun () ->
                    Chat_operation_store.wait_direct_preparation t.operation_store ~now:(t.now ())
                      ~operation_id ~execution_digest:intent.preparation_digest
                      ~observed:intent.preparation_checkpoint ~detail)
                  |> Result.map Option.some
                | None -> Ok None)
             | Some {lane=Chat_operation | Autonomous | Maintenance;_} | None -> Ok None) in
        (match preparation with
         | Error error -> Error (record_operation_error t error)
         | Ok (Some _) ->
           (match !(t.operation_error) with
            | Some (Operation_availability_failure _) -> t.operation_error := None
            | Some (Operation_integrity_failure _) | None -> ());
           (match read_current_projection t t.operation_store ~now:(t.now ()) with
            | Error error -> Error (record_operation_error t error)
            | Ok projection -> publish_operation_projection t projection; Ok ())
         | Ok None ->
        Result.bind (settle_native_call ~operation_id ~policy:(policy ())) (function
          | Native_call_left_for_restart_recovery ->
            (* Not an error: the runner ended without settling the native
               call, so the row stays Running and holds its queue slot until
               a restart resumes it. Say so instead of stopping quietly. *)
            Log.Keeper.warn ~keeper_name:t.keeper_name
              "keeper_owner: operation %s left Running with an active native call after a reported failure; restart will resume it"
              (Chat_operation.Operation_id.to_string operation_id);
            Ok ()
          | Native_call_settleable
          | Native_call_effect_unknown
          | Native_call_closed_without_disposition ->
            fail_running_operation ~operation_id ~kind ~detail ~outcome_ref))
    in
    (* Owner-fiber-local, like every value below that only the command loop
       reads and writes. [parked_autonomous] is the autonomous turn the Owner
       holds until that line's turn comes. [last_line] is the line the last
       turn went to. It comes from this process's own starts and is not
       stored: a restarted Owner starts with no line owed a turn, and no
       durable record depends on which line went last. [contended_slot] is
       the operator's choice of the next turn, kept in memory the same way. *)
    let parked_autonomous : parked_autonomous_turn option ref = ref None in
    let last_line : slot_line option ref = ref None in
    let contended_slot = ref Cs_lines_alternate in
    (* The chat line's runner, when that line has a turn to start. No chat
       child starts while one of these holds. The cheap checks come first and
       [||] stops at the first that holds. A free slot is the caller's check. *)
    let startable_chat_runner state shutdown_operation_id =
      let gates_closed runner =
        Option.is_some shutdown_operation_id
        || (Keeper_owner_reducer.projection state).stopping
        || not (turn_admission_open state)
        || Option.is_some !(t.operation_error)
        || Option.is_some !(t.metadata_error)
        || not (runner.ready ~keeper_name:t.keeper_name)
      in
      match operation_runner with
      | None -> None
      | Some runner when gates_closed runner -> None
      | Some runner ->
        let inventory = Atomic.get t.operation_projection in
        if
          inventory.has_claimable_queued
          && Option.is_none inventory.running_operation_id
        then Some runner
        else None
    in
    let start_chat_child runner =
          last_line := Some Sl_chat;
          contended_slot := Cs_lines_alternate;
          let interrupt_token = Keeper_interrupt_token.fresh () in
          let observation = Keeper_turn_preview_owner.create_turn_observation () in
          publish_turn_in_flight
            t
            (Some { lane = Chat_operation; started_at = t.now ()
                  ; interrupt_token });
          Eio.Fiber.fork ~sw:keeper_sw (fun () ->
            Keeper_turn_preview_owner.with_owner ~interrupt_token ~observation @@ fun () ->
            let claim () = request t (Claim_next_operation (Some interrupt_token)) in
            (* Set by the interrupt capability below, before it fails the
               child switch, so the Owner knows an operator asked for this
               end no matter which exception or value the runner returns. *)
            let operator_interrupted = Atomic.make false in
            let execution, runner_ended =
              try
                Eio.Switch.run (fun child_sw ->
                  Atomic.set chat_claim_open true;
                  Atomic.set t.child_cancel
                    (Some
                       { stop = (fun () -> close_chat_claim (); Eio.Switch.fail child_sw Stop_active_child)
                       ; interrupt =
                           (fun () ->
                              close_chat_claim ();
                              Atomic.set operator_interrupted true;
                              Eio.Switch.fail child_sw
                                Keeper_registry_types.Operator_interrupt)
                       });
                  (* Only the server shutdown hook stops an Owner
                     ([begin_stopping_all]), so both stop branches name the
                     restart. A row whose process died without this commit
                     settles as the same kind at the next boot. *)
                  if (Atomic.get t.projection).Keeper_owner_reducer.stopping
                  then (
                    close_chat_claim ();
                    ( Operation_failed
                        { kind = Chat_operation.Interrupted_by_restart
                        ; detail = "Keeper owner is stopping"
                        ; issue = None; outcome_ref = None
                        }
                    , Child_stopped_by_owner ))
                  else (
                    (* Keep the stop handle through switch teardown, but
                       expire the claim before any release callback runs. *)
                    let result = Fun.protect ~finally:close_chat_claim (fun () ->
                      runner.execute ~sw:child_sw ~keeper_name ~claim) in
                    result, Child_returned))
              with
              | Stop_active_child ->
                ( Operation_failed
                    { kind = Chat_operation.Interrupted_by_restart
                    ; detail = "Keeper owner stopped the active turn"
                    ; issue = None; outcome_ref = None
                    }
                , Child_stopped_by_owner )
              | exn when Keeper_registry_types.is_operator_interrupt exn ->
                (* Typed operator cancellation (#28810): the interrupt route
                   fails the turn switch with this exception. The guard
                   covers every delivery shape — bare, [Cancelled]-wrapped,
                   and [Finally_raised]/[Multiple] combinations
                   (#28868 review). None of them is an internal error. *)
                ( Operation_failed
                    { kind = Chat_operation.Turn_cancelled
                    ; detail = Keeper_registry_types.operator_interrupt_detail
                    ; issue = None; outcome_ref = None
                    }
                , Child_interrupted_by_operator )
              | Eio.Cancel.Cancelled cause ->
                ( Operation_failed
                    { kind = Chat_operation.Turn_cancelled
                    ; detail = Printexc.to_string cause
                    ; issue = None; outcome_ref = None
                    }
                , Child_stopped_by_owner )
              | exn ->
                ( Operation_failed
                    { kind = Chat_operation.Turn_exception
                    ; detail = Printexc.to_string exn
                    ; issue = None; outcome_ref = None
                    }
                , Child_raised )
            in
            let execution = match execution with
              | Operation_failed ({outcome_ref=None; _} as failed) ->
                (match Keeper_turn_preview_owner.observed_turn_ref observation with
                 | None -> execution
                 | Some turn_ref -> Operation_failed
                     {failed with outcome_ref=Some (Ids.Turn_ref.to_string turn_ref)})
              | Operation_failed {outcome_ref=Some _; _}
              | Operation_deferred | Operation_succeeded _ -> execution in
            let ended =
              if Atomic.get operator_interrupted
              then Child_interrupted_by_operator
              else runner_ended
            in
            Atomic.set t.child_cancel None;
            notify
              t
              (Child_finished
                 (Operation_child_finished { execution; ended }))
          )
    in
    (* Start a turn the Owner holds in its own child: an autonomous turn, or a
       maintenance run. [resolve] hears the turn's outcome when it ends. *)
    let start_owned_turn ~lane ~run ~resolve =
                     (* The Owner keeps its slot until the turn settles. The
                        next turn starts after this one ends. *)
                     let interrupt_token = Keeper_interrupt_token.fresh () in
                     let observation = Keeper_turn_preview_owner.create_turn_observation () in
                     publish_turn_in_flight
                       t
                       (Some { lane; started_at = t.now ()
                             ; interrupt_token });
                     Eio.Fiber.fork ~sw:keeper_sw (fun () ->
                       Keeper_turn_preview_owner.with_owner ~interrupt_token ~observation @@ fun () ->
                       let outcome =
                         try
                           Ok
                             (Eio.Switch.run (fun child_sw ->
                                Atomic.set t.child_cancel
                                  (Some
                                     { stop =
                                         (fun () ->
                                            Eio.Switch.fail child_sw Stop_active_child)
                                     ; interrupt =
                                         (fun () ->
                                            Eio.Switch.fail child_sw
                                              Keeper_registry_types.Operator_interrupt)
                                     });
                                run ()))
                         with
                         (* Two different cancellations land here and both
                            belong in [outcome] rather than on the stack.

                            An operator interrupt fails [child_sw] from
                            above, so it is the child's own result;
                            [run_autonomous_turn] re-raises it at the
                            bottom of this file with this backtrace, in the
                            fiber that asked for the turn.

                            An ambient cancellation reaches this fiber
                            because [sw] is the server root switch
                            ([keeper_owner_registry.ml] passes [pool.sw],
                            which is the switch [bin/main_eio.ml] fails on
                            shutdown). Raising here would escape the
                            [Fiber.fork ~sw] body, and eio hands that to
                            [Switch.fail sw] -- so one cancelled turn would
                            turn a clean shutdown into an error exit. It
                            would also skip the [child_cancel] reset, the
                            [notify] below and [resolve], leaving whoever
                            awaits the promise parked forever. *)
                         | exn -> Error (exn, Printexc.get_raw_backtrace ()) (* cancel-guard-ok: carried out as a value and re-raised in the requesting fiber; raising here fails the root switch *)
                       in
                       Atomic.set t.child_cancel None;
                       notify
                         t
                         (Child_finished
                            (Autonomous_child_finished { outcome; resolve })))
    in
    (* Why an autonomous turn cannot start now, in the order an offer is
       refused: a shutdown reservation, closed admission, then a stopping
       Owner. *)
    let autonomous_refusal state shutdown_operation_id =
      match shutdown_operation_id with
      | Some operation_id -> Some (Ok (Shutdown_requested operation_id))
      | None when not (turn_admission_open state) -> Some (Ok Admission_paused)
      | None ->
        (match reject_if_stopping state (fun () -> Ok ()) with
         | Error error -> Some (Error error)
         | Ok () -> None)
    in
    let answer_autonomous (Parked_autonomous_turn { resolve; _ }) answer =
      parked_autonomous := None;
      Eio.Promise.resolve resolve (Result.map (fun block -> Autonomous_busy block) answer)
    in
    let start_parked_autonomous (Parked_autonomous_turn { run; resolve; _ }) =
      parked_autonomous := None;
      last_line := Some Sl_autonomous;
      start_owned_turn ~lane:Autonomous ~run ~resolve
    in
    let rec start_next_turn state shutdown_operation_id =
      (* A parked turn that can no longer start hears why instead of waiting. *)
      (match !parked_autonomous with
       | None -> ()
       | Some parked ->
         Option.iter (answer_autonomous parked) (autonomous_refusal state shutdown_operation_id));
      (* A free slot goes to the line that did not take the last turn when that
         line has a turn to start, and to the other line otherwise (RFC
         a-keeper-takes-every-waiting-message-in-one-turn 4.1-3). Whose turn it
         is follows from [last_line] and the operator's choice in
         [contended_slot] alone: no clock, weight or priority enters. A
         running turn is never ended for the other line, and an autonomous
         turn that admits no row still counts as that line's turn. *)
      match Atomic.get t.turn_in_flight with
      | Some _ -> ()
      | None ->
        (match
           Keeper_scheduling_laws.select_slot_winner
             !contended_slot
             !last_line
             (startable_chat_runner state shutdown_operation_id)
             !parked_autonomous
         with
         | Keeper_scheduling_laws.Ss_none -> ()
         | Keeper_scheduling_laws.Ss_chat runner -> start_chat_child runner
         | Keeper_scheduling_laws.Ss_autonomous parked -> start_parked_autonomous parked)
    and loop state =
        (* Every command that can raise the fence returns here, so a fence up
           now has a recovery wake armed before the mailbox waits again; no
           client command is needed to lift it (#36205). *)
        arm_store_recovery_wake ();
        if (Atomic.get t.operation_projection).channel_observation_due then
          schedule_cooling_retry_wake ~delay:store_recovery_retry_sec;
        (* The drain is the only writer; decisions and external observers
           read the same published shutdown reservation. *)
        let shutdown_operation_id = Atomic.get t.shutdown_operation_id in
        let exact_interrupt target =
          (* Both names are compared against Owner state only. The token is the
             one minted with the slot, so it lives exactly as long as the child
             does; the inner agent switch a turn registers in [Keeper_registry]
             ends earlier and cannot serve as a stop handle. The cancel
             capability is the child's own switch: failing it reaches every
             request and delivery fiber the child forked, and the child's real
             teardown releases the slot.

             [Fiber.fork] runs the child body before this loop resumes (Eio 1.3:
             "fn runs immediately, without switching to any other fiber first")
             and that body publishes [child_cancel] first. So a held slot with
             an empty [child_cancel] means the execution has already returned
             and only its durable settle is pending. Both names are checked
             against the slot itself, so a durable projection that outlives a
             released slot (a failed settle) cannot keep answering "settling".

             A maintenance run holds the slot for an internal transaction
             whose caller expects a value or a typed error, not an operator
             cancellation; a chat stop names it and cancels nothing.

             A chat operation id names the child of the [Chat_operation] lane
             that claimed it. The durable running id can outlive that child (a
             refused settle leaves the row Running after the slot is released),
             and an autonomous cycle may then hold the slot. [~autonomous_ok]
             is false for an operation id, so that cycle is reported as
             [Interrupt_held_by_autonomous_turn] and is not cancelled. An
             observed-turn token names the slot's own occupant, so any
             non-maintenance lane may be its target. *)
          let resolve_held ~autonomous_ok holds =
            match Atomic.get t.turn_in_flight with
            | None -> Interrupt_not_current
            | Some _ when not holds -> Interrupt_not_current
            | Some { lane = Maintenance; _ } -> Interrupt_maintenance_running
            | Some { lane = Autonomous; _ } when not autonomous_ok ->
              Interrupt_held_by_autonomous_turn
            | Some { lane = Autonomous | Chat_operation; _ } ->
              (match Atomic.get t.child_cancel with
               | Some cancel -> Interrupt_now cancel.interrupt
               | None -> Interrupt_settling)
          in
          match target with
          | Observed_turn { interrupt_token } ->
            Ok (resolve_held ~autonomous_ok:true
              (match Atomic.get t.turn_in_flight with
               | Some turn -> Keeper_interrupt_token.equal turn.interrupt_token interrupt_token
               | None -> false))
          | Direct_operation expected ->
            (* A member can observe Run_started before Batch_bound reaches its
               socket. Resolve only its immutable durable membership, never
               substitute whichever operation happens to be running. *)
            (match run_operation_read t ~label:"resolve exact interrupt execution" (fun () ->
               Chat_operation_store.get t.operation_store expected) with
             | Error _ as error -> error
             | Ok None -> Ok Interrupt_not_current
             | Ok (Some operation) ->
               let expected = match operation.Chat_operation.batch_membership with
                 | Some member -> member.execution_id
                 | None -> operation.operation_id in
               Ok (resolve_held ~autonomous_ok:false
                 (match (Atomic.get t.operation_projection).running_operation_id with
                  | Some running -> Operation_id.equal running expected
                  | None -> false)))
        in
        (* What interrupting [target] came to; [None] when there is no
           target to interrupt. *)
        let signal_exact target =
          Option.map (fun target ->
            match exact_interrupt target with
            | Error error -> Operation_interrupt_failed (error_to_string error)
            | Ok Interrupt_not_current ->
              Operation_not_current
                { running_operation_id = (Atomic.get t.operation_projection).running_operation_id }
            | Ok Interrupt_settling -> Operation_settling
            | Ok Interrupt_maintenance_running -> Operation_maintenance_running
            | Ok Interrupt_held_by_autonomous_turn -> Operation_slot_held_by_autonomous_turn
            | Ok (Interrupt_now interrupt) -> signal_interrupt interrupt) target
        in
        match Eio.Stream.take t.mailbox with
        | Command (Exact_projection, resolve) ->
          Eio.Promise.resolve resolve (Ok (Keeper_owner_reducer.projection state));
          loop state
        | Command (Complete_restart_settlement (prior_writers, journal_terminal), resolve) ->
          if Option.is_some (Atomic.get t.turn_in_flight) && !(t.pending_restart_calls) <> []
          then (
            Eio.Promise.resolve resolve (Error (Operation_rejected Chat_operation_store.Native_call_unsettled));
            loop state)
          else
            (* An inherited call this settlement does not close was last
               written by a process that has exited, if the registry says the
               earlier writers did. That covers the calls this settlement
               requeues and the ones an earlier restart requeued that nothing
               claimed, which have no Running row for it to read. [closed] are
               the calls it closed with their operations. *)
            let admit_exited_writers ~closed =
              (match prior_writers with
               | Prior_writers_exited ->
                 t.writer_exited_calls :=
                   Call_id_set.union !(t.writer_exited_calls)
                     (Call_id_set.diff !(t.inherited_calls) closed)
               | Prior_writers_unproven -> ());
              t.inherited_calls := Call_id_set.empty
            in
            let response =
              try
                match !(t.pending_restart_calls) with
                | [] ->
                  admit_exited_writers ~closed:Call_id_set.empty;
                  Ok []
                | pending ->
                  let observations = List.map (fun observed ->
                    let terminal = journal_terminal observed in
                    (match terminal with
                     | Ok _ -> ()
                     | Error detail ->
                       Log.Keeper.warn ~keeper_name:t.keeper_name
                         "restart journal read failed operation=%s: %s"
                         (Operation_id.to_string observed.Chat_operation_store.operation.operation_id) detail);
                    observed, terminal) pending in
                  let settlement_now = t.now () in
                  let settled = run_operation_store ~label:"complete Keeper restart settlement" (fun () ->
                    Chat_operation_store.settle_running_without_executor_with_journal_terminal
                      ~observations ~cause:Chat_operation_store.After_process_restart
                      t.operation_store ~now:settlement_now) in
                  (match settled with
                   | Error error -> Error (record_operation_error t error)
                   | Ok interrupted ->
                     release_committed_checkpoints ~keeper_name:t.keeper_name
                       ~session_root:t.session_root t.operation_store;
                     (match read_current_projection t t.operation_store ~now:(t.now ()) with
                      | Error error -> Error (record_operation_error t error)
                      | Ok projection ->
                        (match run_operation_store ~label:"read committed restart failures" (fun () ->
                           interrupted_batches t.operation_store interrupted) with
                         | Error error -> Error (record_operation_error t error)
                         | Ok failed ->
                           let interrupted_here (observed : Chat_operation_store.restart_native_call) =
                             List.exists (fun (operation : Chat_operation.t) ->
                                 Operation_id.equal operation.operation_id
                                   observed.operation.operation_id) interrupted in
                           admit_exited_writers
                             ~closed:(List.fold_left
                                (fun closed (observed : Chat_operation_store.restart_native_call) ->
                                   if interrupted_here observed
                                   then Call_id_set.add observed.call.Keeper_native_call.call_id closed
                                   else closed)
                                Call_id_set.empty pending);
                           log_restart_settlement ~keeper_name:t.keeper_name ~observations
                             ~interrupted_here;
                           t.pending_restart_calls := [];
                           publish_operation_projection t projection;
                           Keeper_waiting_inventory_broadcast.changed ~base_path:t.base_path
                             ~keeper_name:t.keeper_name ~source:Keeper_waiting_inventory_broadcast.Chat_operation;
                           project_interrupted_by_restart ~operation_runner:t.operation_runner
                             ~keeper_name:t.keeper_name failed;
                           Ok failed)))
              with
              | Eio.Cancel.Cancelled _ as exn -> raise exn
              | exn -> Error (Store_unavailable ("restart journal settlement raised: " ^ Printexc.to_string exn))
            in
            (match response with
             | Ok _ ->
               Eio.Promise.resolve resolve response;
               start_next_turn state shutdown_operation_id;
               loop state
             | Error _ ->
               (* No child owns this handle. Match failed initial startup:
                  close it and let the registry fence only this exact Owner. *)
               (match run_operation_store ~label:"close failed startup operation store"
                   (fun () -> Chat_operation_store.close t.operation_store) with
                | Ok () -> ()
                | Error error -> Log.Keeper.error ~keeper_name:t.keeper_name
                    "startup operation store close failed: %s"
                    (Chat_operation_store.error_to_string error));
               Eio.Promise.resolve resolve response;
               (* The owner leaves the drain rather than looping: this handle is
                  closed, so no queued or future command can be answered. The
                  drain runs in [Eio.Fiber.fork_daemon], whose callback must
                  return [`Stop_daemon]. *)
               `Stop_daemon)
        | Command (Apply_meta (command,initial_input), resolve) ->
          (match !(t.metadata_error) with
           | Some fault ->
             (* The metadata snapshot store is fenced until a restart. An
                operation-store fault never reaches here: it no longer blocks a
                metadata commit. *)
             Eio.Promise.resolve resolve
               (Error (Store_fenced (metadata_fault_detail fault)));
             loop state
           | None ->
          let operation_store_ready =
            match initial_input with
            | Some seed ->
              reject_if_stopping state (fun () ->
                reject_if_shutdown shutdown_operation_id (fun () ->
                  let open Result.Syntax in
                  let* meta = match command, (Keeper_owner_reducer.projection state).meta,
                      Atomic.get t.turn_in_flight with
                    | Keeper_owner_reducer.Create meta,None,None -> Ok meta
                    | (Create _ | Pause _ | Resume _ | Reset_latch _ | Retain_shutdown_latch _
                      | Update_profile _ | Delete_if_snapshot _ | Commit_turn_runtime _ | Allocate_turn _
                      | Set_current_task _),
                        (Some _ | None),(Some _ | None) ->
                      Error (Operation_rejected (Chat_operation_store.Invalid_input
                        "initial input creation requires an empty idle Owner")) in
                  let* () = reopen_operation_store_if_missing t in
                  let* reference = Keeper_input_birth.validate ~session_root:t.session_root
                    ~keeper_name:t.keeper_name ~meta seed
                    |> Result.map_error (fun cause -> Operation_rejected (Chat_operation_store.Invalid_input
                      (Keeper_input_birth.error_to_string cause))) in
                  let* installed,_ = run_operation_command t ~label:"register created trace input" (fun () ->
                    Chat_operation_store.register_created_input_checkpoint t.operation_store ~checkpoint:reference) in
                  match installed with
                  | Chat_operation_store.Input_checkpoint_updated -> Ok ()
                  | Input_checkpoint_source_changed _ -> Error (Operation_rejected
                      (Chat_operation_store.Invalid_input "created trace input already names another checkpoint"))))
            | None -> match command, (Keeper_owner_reducer.projection state).meta with
            | Keeper_owner_reducer.Create _, None ->
              reopen_operation_store_if_missing t
            | (Keeper_owner_reducer.Create _, Some _)
            | ((Keeper_owner_reducer.Pause _ | (Keeper_owner_reducer.Resume _ | (Keeper_owner_reducer.Reset_latch _ | (Keeper_owner_reducer.Retain_shutdown_latch _ | (Keeper_owner_reducer.Update_profile _ | (Keeper_owner_reducer.Delete_if_snapshot _ | (Keeper_owner_reducer.Commit_turn_runtime _ | (Keeper_owner_reducer.Allocate_turn _ | Keeper_owner_reducer.Set_current_task _)))))))), _) -> Ok ()
          in
          (match operation_store_ready with
           | Error error ->
             Eio.Promise.resolve resolve (Error error);
             loop state
           | Ok () ->
             (* A fenced operation store must not block a metadata commit; try
                to reopen it opportunistically so a chat child can start after
                the commit, but do not gate the commit on the result. *)
             (* fire-and-forget: the reopen's result is not read. *)
             ignore (recover_operation_availability t : (unit, error) result);
             (match Keeper_owner_reducer.apply_meta state command with
              | Error error ->
                Eio.Promise.resolve resolve (Error (Reducer_rejected error));
                loop state
              | Ok transition ->
                let previous = (Keeper_owner_reducer.projection state).meta in
                (match apply_transition t store state transition with
                 | Error (state, error) ->
                   Eio.Promise.resolve resolve (Error error);
                   loop state
                 | Ok state ->
                   let current = (Keeper_owner_reducer.projection state).meta in
                   Eio.Promise.resolve resolve (Ok current);
                   if Keeper_fork_order.lifetime_changed previous current
                      && (Atomic.get t.operation_projection).queued_count > 0 then
                     ignore (run_operation_command t ~label:"recheck channel predecessors"
                       (fun () -> Ok ()) : (unit * operation_projection, error) result);
                   start_next_turn state shutdown_operation_id;
                   loop state))))
        | Command (Exact_operation operation_id, resolve) ->
          let response =
            run_operation_read t ~label:"lookup Keeper chat operation" (fun () ->
              Chat_operation_store.get t.operation_store operation_id)
          in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Operations_beginning_with { prefix; counted }, resolve) ->
          let response =
            run_operation_read t ~label:"find Keeper chat operations by id beginning" (fun () ->
              Chat_operation_store.operations_beginning_with t.operation_store ~prefix ~counted)
          in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Enter_direct_preparation {operation_id;execution_digest;child}, resolve) ->
          let response = match Atomic.get t.turn_in_flight,
              (Atomic.get t.operation_projection).running_operation_id with
            | Some {lane=Chat_operation;interrupt_token;_}, Some running
                when Keeper_interrupt_token.equal child interrupt_token && Operation_id.equal operation_id running ->
              run_operation_command t ~label:"admit official checkpoint dispatch" (fun () ->
                Chat_operation_store.enter_direct_preparation t.operation_store ~now:(t.now ()) ~operation_id ~execution_digest)
              |> Result.map fst
            | (Some {lane=Autonomous;_} | Some {lane=Maintenance;_}), _
            | Some {lane=Chat_operation;_}, Some _
            | None, _ | Some _, None ->
              Error (Operation_rejected (Chat_operation_store.Invalid_input
                "official dispatch admission requires its exact executing child")) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Direct_preparation_wait operation_id, resolve) ->
          let response = run_operation_read t ~label:"read direct preparation wait" (fun () ->
            Chat_operation_store.direct_preparation_wait t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Wait_direct_preparation {operation_id;execution_digest;observed;failure;child}, resolve) ->
          let response = match Keeper_internal_error.guidance_preparation_failure failure,
              Atomic.get t.turn_in_flight, (Atomic.get t.operation_projection).running_operation_id with
            | Some detail, Some {lane=Chat_operation;interrupt_token;_}, Some running
                when Keeper_interrupt_token.equal child interrupt_token
                  && Operation_id.equal operation_id running ->
              let response = run_operation_command t ~label:"retain direct preparation wait" (fun () ->
                Chat_operation_store.wait_direct_preparation t.operation_store ~now:(t.now ())
                  ~operation_id ~execution_digest ~observed ~detail)
                |> Result.map fst in
              (match response with
               | Error (Store_unavailable _ | Store_fenced _) ->
                 unpersisted_preparation_wait := Some
                   {preparation_operation=operation_id;preparation_digest=execution_digest;
                    preparation_checkpoint=observed;preparation_failure=failure;preparation_child=child}
               | Ok _ -> unpersisted_preparation_wait := None
               | Error (Reducer_rejected _ | Operation_rejected _ | Owner_stopping | Owner_closed) -> ());
              response
            | None, _, _
            | Some _, None, _
            | Some _, Some _, None
            | Some _, (Some {lane=Autonomous;_} | Some {lane=Maintenance;_}), _
            | Some _, Some {lane=Chat_operation;_}, Some _ ->
              Error (Operation_rejected (Chat_operation_store.Invalid_input
                "preparation wait requires its exact executing child and a pre-dispatch preparation failure")) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Retry_direct_preparation {operation_id;expected_revision;execution_digest}, resolve) ->
          let response = reject_if_stopping state (fun () ->
            run_operation_command t ~label:"retry retained direct preparation" (fun () ->
              Chat_operation_store.retry_direct_preparation t.operation_store ~now:(t.now ())
                ~operation_id ~expected_revision ~execution_digest)
            |> Result.map fst) in
          Eio.Promise.resolve resolve response;
          (match response with Ok _ -> start_next_turn state shutdown_operation_id | Error _ -> ());
          loop state
        | Command (Direct_checkpoint operation_id, resolve) ->
          let response = run_operation_read t ~label:"read direct cooperative checkpoint" (fun () ->
            Chat_operation_store.direct_checkpoint t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Direct_native_call operation_id, resolve) ->
          let response = run_operation_read t ~label:"read direct native execution" (fun () ->
            Chat_operation_store.direct_native_call t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Native_call_writer call_id, resolve) ->
          let writer =
            if Call_id_set.mem call_id !(t.writer_exited_calls) then Writer_exited
            else Writer_unproven in
          Eio.Promise.resolve resolve (Ok writer);
          loop state
        | Command (Current_input_checkpoint, resolve) ->
          let response = match (Keeper_owner_reducer.projection state).meta with
            | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
                "current input observation requires Keeper metadata"))
            | Some meta ->
              run_operation_read t ~label:"observe current Keeper input" (fun () ->
                Chat_operation_store.input_checkpoint t.operation_store ~trace_id:meta.runtime.trace_id)
              |> Result.map (fun observation -> {trace_id=meta.runtime.trace_id;
                   session_root=t.session_root;observation}) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Input_checkpoint trace_id, resolve) ->
          let response = run_operation_read t ~label:"read input checkpoint owner" (fun () ->
            Chat_operation_store.input_checkpoint t.operation_store ~trace_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Begin_history_clear caller, resolve) ->
          let response = reject_if_stopping state (fun () ->
            reject_if_shutdown shutdown_operation_id (fun () ->
              match (Keeper_owner_reducer.projection state).meta,
                  Atomic.get t.turn_in_flight, Atomic.get t.child_cancel with
              | Some meta, Some {lane=Maintenance;interrupt_token;_}, Some _
                  when Keeper_interrupt_token.equal caller interrupt_token ->
                (match run_operation_command t ~label:"admit operator history clear" (fun () ->
                   Chat_operation_store.history_clear_input_checkpoint t.operation_store ~trace_id:meta.runtime.trace_id) with
                 | Ok (observed,_) -> Ok {clear_child=interrupt_token;
                     clear_authority=Keeper_history_clear.authorize ~session_root:t.session_root ~trace_id:meta.runtime.trace_id ~observed}
                 | Error _ as error -> error)
              | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
                Error (Operation_rejected (Chat_operation_store.Invalid_input
                  "history clear admission requires the original maintenance child")))) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Commit_history_clear (writer,receipt), resolve) ->
          let authority=writer.clear_authority in
          let response = match (Keeper_owner_reducer.projection state).meta,
              Atomic.get t.turn_in_flight, Atomic.get t.child_cancel with
            | Some meta,Some {lane=Maintenance;interrupt_token;_},Some _
                when Keeper_interrupt_token.equal interrupt_token writer.clear_child
                  && Keeper_id.Trace_id.equal meta.runtime.trace_id (Keeper_history_clear.trace_id authority)
                  && Keeper_history_clear.belongs_to receipt authority ->
              (match run_operation_command t ~label:"commit operator history input clear" (fun () ->
                 Chat_operation_store.commit_history_clear_input_checkpoint
                   ~allow_turn_reset:(Keeper_history_clear.allows_turn_reset receipt)
                   t.operation_store
                   ~trace_id:meta.runtime.trace_id ~observed:(Keeper_history_clear.predecessor authority)
                   ~checkpoint:(Keeper_history_clear.checkpoint receipt)) with
               | Ok (Chat_operation_store.Input_checkpoint_updated,_) -> Ok ()
               | Ok (Chat_operation_store.Input_checkpoint_source_changed _,_) ->
                 Error (Operation_rejected (Chat_operation_store.Invalid_input
                   "history clear input predecessor changed; reconcile both stores before a fresh clear"))
               | Error _ as error -> error)
            | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
              Error (Operation_rejected (Chat_operation_store.Invalid_input
                "history clear receipt no longer belongs to its original maintenance child and trace")) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Begin_input_checkpoint (trace_id, caller), resolve) ->
          let response = reject_if_stopping state (fun () ->
            reject_if_shutdown shutdown_operation_id (fun () ->
              match (Keeper_owner_reducer.projection state).meta,
                    Atomic.get t.turn_in_flight, Atomic.get t.child_cancel with
              | Some meta, Some {lane=(Autonomous | Chat_operation) as lane; interrupt_token;_}, Some _
                  when Keeper_id.Trace_id.equal meta.runtime.trace_id trace_id
                    && Keeper_interrupt_token.equal caller interrupt_token ->
                run_operation_read t ~label:"capture input checkpoint predecessor" (fun () ->
                  Chat_operation_store.input_checkpoint t.operation_store ~trace_id)
                |> fun observation -> Result.bind observation (function
                  | Chat_operation_store.Prior_input_unavailable ->
                    Error (Operation_rejected (Chat_operation_store.Invalid_input
                      "prior input history is unavailable; reconcile before dispatch"))
                  | (Chat_operation_store.Input_unobserved | Chat_operation_store.Input_observed _) as observed ->
                    let input_reference = match observed with
                      | Chat_operation_store.Input_observed reference -> Some reference
                      | Input_unobserved | Prior_input_unavailable -> None in
                    Ok {input_trace=trace_id;input_child=interrupt_token;input_lane=lane;input_reference})
              | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
                Error (Operation_rejected (Chat_operation_store.Invalid_input
                  "input writer requires the current executing child and trace")))) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Advance_input_checkpoint (writer, change), resolve) ->
          let checkpoint, lane = match change with
            | Autonomous_input {checkpoint;_} -> checkpoint, Autonomous
            | Direct_input {checkpoint;_} -> checkpoint, Chat_operation in
          let response = match (Keeper_owner_reducer.projection state).meta,
              Atomic.get t.turn_in_flight, Atomic.get t.child_cancel with
            | Some meta, Some flight, Some _
                when Keeper_id.Trace_id.equal meta.runtime.trace_id writer.input_trace
                  && Keeper_id.Trace_id.equal checkpoint.trace_id writer.input_trace
                  && Keeper_interrupt_token.equal flight.interrupt_token writer.input_child
                  && flight.lane = writer.input_lane && flight.lane = lane ->
              let persist () = match change with
                | Autonomous_input {checkpoint;allow_turn_reset} ->
                  Chat_operation_store.update_input_checkpoint ~allow_turn_reset t.operation_store
                    ~observed:writer.input_reference ~checkpoint
                | Direct_input {operation_id;execution_digest;call_id;observed;checkpoint;allow_turn_reset} ->
                  Chat_operation_store.update_direct_input_checkpoint ~allow_turn_reset t.operation_store ~now:(t.now ())
                    ~operation_id ~execution_digest ~call_id ~observed
                    ~observed_input:writer.input_reference ~checkpoint in
              (match run_operation_command t ~label:"publish exact input checkpoint" persist with
               | Ok (Chat_operation_store.Input_checkpoint_updated,_) ->
                 Ok {writer with input_reference=Some checkpoint}
               | Ok (Chat_operation_store.Input_checkpoint_source_changed _,_) ->
                 Error (Operation_rejected (Chat_operation_store.Invalid_input
                   "input checkpoint predecessor changed; reconcile actual owner"))
               | Error _ as error -> error)
            | (Some _ | None),(Some _ | None),(Some _ | None) ->
              Error (Operation_rejected (Chat_operation_store.Invalid_input
                "input checkpoint writer no longer owns this executing child and trace")) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Bind_retired_input_cut (writer,{operation_id;execution_digest;observed;call;cut}), resolve) ->
          let checkpoint=Keeper_input_history_cut.checkpoint cut in
          let response=reject_if_stopping state (fun () ->
            reject_if_shutdown shutdown_operation_id (fun () ->
              match (Keeper_owner_reducer.projection state).meta,
                  Atomic.get t.turn_in_flight, Atomic.get t.child_cancel with
              | Some meta,Some {lane=Chat_operation;interrupt_token;_},Some _
                  when writer.input_lane=Chat_operation
                    && Keeper_id.Trace_id.equal meta.runtime.trace_id writer.input_trace
                    && Keeper_id.Trace_id.equal checkpoint.trace_id writer.input_trace
                    && Keeper_interrupt_token.equal interrupt_token writer.input_child ->
                (match Keeper_input_history_cut.validate_native cut ~observed ~call with
                 | Error detail -> Error (Operation_rejected (Chat_operation_store.Invalid_input detail))
                 | Ok () ->
                   match run_operation_command t ~label:"bind retired input history cut" (fun () ->
                     Chat_operation_store.bind_direct_input_checkpoint t.operation_store ~now:(t.now ())
                       ~operation_id ~execution_digest ~observed ~call
                       ~observed_input:writer.input_reference ~checkpoint) with
                   | Ok (Chat_operation_store.Input_checkpoint_updated,_) ->
                     Ok {writer with input_reference=Some checkpoint}
                   | Ok (Chat_operation_store.Input_checkpoint_source_changed _,_) ->
                     Error (Operation_rejected (Chat_operation_store.Invalid_input
                       "input history cut predecessor changed; reconcile both owners"))
                   | Error _ as error -> error)
              | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
                Error (Operation_rejected (Chat_operation_store.Invalid_input
                  "input history cut requires its original direct child and trace")))) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Update_direct_native_call {operation_id; execution_digest; change}, resolve) ->
          let persist () = run_operation_command t ~label:"persist direct native execution" (fun () ->
            Chat_operation_store.update_direct_native_call t.operation_store ~now:(t.now ())
              ~operation_id ~execution_digest change) |> Result.map fst in
          (* Bind admits a call for dispatch, a fresh one or a resumed one, so a
             stopping owner refuses it. Checkpoint and Terminal record what the
             bound call already did; its cancelled child still reports them
             while the owner drains, and the settlement reads them. *)
          let response = match change with
            | Keeper_native_call.Bind {call; _} ->
              let response = reject_if_stopping state persist in
              (* From this bind on, this process writes the call's execution. *)
              (match response with
               | Ok () ->
                 let call_id = call.Keeper_native_call.call_id in
                 t.writer_exited_calls := Call_id_set.remove call_id !(t.writer_exited_calls);
                 t.inherited_calls := Call_id_set.remove call_id !(t.inherited_calls)
               | Error _ -> ());
              response
            | Keeper_native_call.Checkpoint _ | Keeper_native_call.Terminal _ -> persist () in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Begin_direct_input_response {operation_id;observed;child}, resolve) ->
          let response = reject_if_stopping state (fun () ->
            reject_if_shutdown shutdown_operation_id (fun () ->
              match (Keeper_owner_reducer.projection state).meta,
                  Atomic.get t.turn_in_flight, Atomic.get t.child_cancel with
              | Some meta,Some {lane=Maintenance;interrupt_token;_},Some _
                  when not meta.paused && Keeper_interrupt_token.equal child interrupt_token
                    && Keeper_id.Trace_id.equal meta.runtime.trace_id observed.checkpoint.trace_id ->
                run_operation_read t ~label:"capture original direct input response" (fun () ->
                  let open Result.Syntax in
                  let* operation = Chat_operation_store.get t.operation_store operation_id in
                  let* operation = match operation with
                    | Some ({Chat_operation.state=Queued;_} as operation) -> Ok operation
                    | Some {state=(Running _ | Succeeded _ | Failed _ | Cancelled _);_} | None ->
                      Error (Chat_operation_store.Invalid_input "response original operation is no longer queued") in
                  let* waiting = Chat_operation_store.direct_input_wait t.operation_store ~operation_id in
                  let* input = Chat_operation_store.input_checkpoint t.operation_store ~trace_id:meta.runtime.trace_id in
                  let* recorded = Chat_operation_store.direct_input_response_intent t.operation_store ~operation_id in
                  match waiting,input with
                  | Some waiting,Chat_operation_store.Input_observed reference
                      when Keeper_semantic_execution.equal_input_wait waiting observed
                        && Keeper_checkpoint_ref.equal reference waiting.checkpoint ->
                    Ok {response_child=child;response_operation=operation_id;response_digest=operation.execution_digest;
                      response_authority=Keeper_input_wait_response.authorize ~session_root:t.session_root ~operation_id ~waiting ~destination:Keeper_semantic_execution.Canonical_input ~recorded}
                  | (Some _ | None),(Input_observed _ | Input_unobserved | Prior_input_unavailable) ->
                    Error (Chat_operation_store.Invalid_input "response no longer names the exact original wait and input owner"))
              | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
                Error (Operation_rejected (Chat_operation_store.Invalid_input
                  "response admission requires its unpaused original maintenance child and trace")))) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Prepare_direct_input_response (writer,plan), resolve) ->
          let observed=Keeper_input_wait_response.waiting writer.response_authority in
          let response=reject_if_stopping state (fun () ->
            reject_if_shutdown shutdown_operation_id (fun () ->
              match (Keeper_owner_reducer.projection state).meta,
                  Atomic.get t.turn_in_flight,Atomic.get t.child_cancel with
              | Some meta,Some {lane=Maintenance;interrupt_token;_},Some _
                  when not meta.paused && Keeper_interrupt_token.equal interrupt_token writer.response_child
                    && Keeper_id.Trace_id.equal meta.runtime.trace_id observed.checkpoint.trace_id
                    && Keeper_input_wait_response.plan_belongs_to plan writer.response_authority ->
                run_operation_command t ~label:"record original input response intent" (fun () ->
                  Chat_operation_store.prepare_direct_input_response t.operation_store ~now:(t.now ())
                    ~operation_id:writer.response_operation ~execution_digest:writer.response_digest
                    ~intent:(Keeper_input_wait_response.planned_intent plan)) |> Result.map fst
              | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
                Error (Operation_rejected (Chat_operation_store.Invalid_input
                  "response intent lost its original unpaused maintenance child and trace")))) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Commit_direct_input_response (writer,receipt), resolve) ->
          let observed=Keeper_input_wait_response.waiting writer.response_authority in
          let response = match (Keeper_owner_reducer.projection state).meta,
              Atomic.get t.turn_in_flight,Atomic.get t.child_cancel with
            | Some meta,Some {lane=Maintenance;interrupt_token;_},Some _
                when not meta.paused && Keeper_interrupt_token.equal interrupt_token writer.response_child
                  && Keeper_id.Trace_id.equal meta.runtime.trace_id observed.checkpoint.trace_id
                  && Keeper_input_wait_response.belongs_to receipt writer.response_authority ->
              run_operation_command t ~label:"accept original direct input response" (fun () ->
                Chat_operation_store.resolve_direct_input_wait t.operation_store ~now:(t.now ())
                  ~operation_id:writer.response_operation ~execution_digest:writer.response_digest
                  ~installed:(Keeper_input_wait_response.installed_intent receipt)) |> Result.map fst
            | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),(Some _ | None) ->
              Error (Operation_rejected (Chat_operation_store.Invalid_input
                "response receipt lost its original unpaused maintenance child and trace")) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Direct_input_wait operation_id, resolve) ->
          let response = run_operation_read t ~label:"read original direct input wait" (fun () ->
            Chat_operation_store.direct_input_wait t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Direct_input_restart operation_id, resolve) ->
          let response = run_operation_read t ~label:"read original direct input restart" (fun () ->
            Chat_operation_store.direct_input_restart t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Defer_direct_input_wait {operation_id;child;request}, resolve) ->
          let response = match (Keeper_owner_reducer.projection state).meta,
              Atomic.get t.turn_in_flight, Atomic.get t.child_cancel,
              (Atomic.get t.operation_projection).running_operation_id with
            | Some meta,Some {lane=Chat_operation;interrupt_token;_},Some _,Some running
                when Keeper_interrupt_token.equal child interrupt_token
                  && Operation_id.equal operation_id running ->
              (match run_operation_read t ~label:"read exact original input wait" (fun () ->
                 prepare_direct_input_wait t ~trace_id:meta.runtime.trace_id ~operation_id ~request) with
               | Error _ as error -> error
               | Ok (operation,waiting) ->
                 run_operation_command t ~label:"defer original direct input wait" (fun () ->
                   Chat_operation_store.defer_direct_input_wait t.operation_store ~now:(t.now ())
                     ~operation_id ~execution_digest:operation.execution_digest ~waiting)
                 |> Result.map fst)
            | (Some _ | None),(Some {lane=(Autonomous | Chat_operation | Maintenance);_} | None),
                (Some _ | None),(Some _ | None) ->
              Error (Operation_rejected (Chat_operation_store.Invalid_input
                "input waiting requires its original executing direct child")) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Defer_direct_checkpoint {operation_id; execution_digest; checkpoint; receipt_waits}, resolve) ->
          let response = run_operation_command t ~label:"defer direct cooperative checkpoint" (fun () ->
            Chat_operation_store.defer_direct_checkpoint ~receipt_waits t.operation_store ~now:(t.now ())
              ~operation_id ~execution_digest ~checkpoint) |> Result.map fst in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Receipt_arrived {request_id; resolution}, resolve) ->
          let response = run_operation_command t ~label:"record a retained receipt arrival" (fun () ->
            Chat_operation_store.resolve_receipt t.operation_store ~now:(t.now ())
              ~request_id ~resolution) |> Result.map fst in
          Eio.Promise.resolve resolve response;
          (* A task whose last pending receipt arrived is claimable now. Any
             other outcome changed nothing, so no claim is newly possible. *)
          (match response with
           | Ok Chat_operation_store.Receipt_resolved -> start_next_turn state shutdown_operation_id
           | Ok (Chat_operation_store.Receipt_already_arrived | Chat_operation_store.Receipt_without_owner)
           | Error _ -> ());
          loop state
        | Command (Settle_lost_receipt {request_id; retain}, resolve) ->
          (* The entry is read, the receipt written and the entry resolved in
             this one command, so no arrival, claim or second settlement runs
             between the read and the write. The write is outside the store's
             transaction, and a failed write is not a store fault. *)
          let response =
            match run_operation_read t ~label:"read a receipt wait" (fun () ->
              Chat_operation_store.receipt_entry t.operation_store ~request_id) with
            | Error _ as error -> error
            | Ok Chat_operation_store.Receipt_entry_absent ->
              Ok Chat_operation_store.Receipt_without_owner
            | Ok Chat_operation_store.Receipt_entry_arrived ->
              Ok Chat_operation_store.Receipt_already_arrived
            | Ok Chat_operation_store.Receipt_entry_pending ->
              (* An exception from the caller's write must not leave the loop:
                 the Owner would answer no later command. *)
              let written =
                try retain () with
                | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
                | exn ->
                  Error (Printf.sprintf "writing the lost receipt raised: %s" (Printexc.to_string exn)) in
              (match written with
               | Error detail -> Error (Store_unavailable detail)
               | Ok () ->
                 run_operation_command t ~label:"record a lost receipt source" (fun () ->
                   Chat_operation_store.resolve_receipt t.operation_store ~now:(t.now ())
                     ~request_id ~resolution:Keeper_semantic_execution.Source_lost)
                 |> Result.map fst) in
          Eio.Promise.resolve resolve response;
          (match response with
           | Ok Chat_operation_store.Receipt_resolved -> start_next_turn state shutdown_operation_id
           | Ok (Chat_operation_store.Receipt_already_arrived | Chat_operation_store.Receipt_without_owner)
           | Error _ -> ());
          loop state
        | Command (Resume_direct_checkpoint {operation_id; observed}, resolve) ->
          let response = run_operation_command t ~label:"resume direct cooperative checkpoint" (fun () ->
            Chat_operation_store.resume_direct_checkpoint t.operation_store ~now:(t.now ())
              ~operation_id ~observed) |> Result.map fst in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Direct_runtime_retry operation_id, resolve) ->
          let response = run_operation_read t ~label:"read direct runtime continuation" (fun () ->
            Chat_operation_store.direct_runtime_retry t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Defer_direct_runtime_retry {operation_id; execution_digest; continuation; retry_wait}, resolve) ->
          let response = run_operation_command t ~label:"defer direct runtime continuation" (fun () ->
            Chat_operation_store.defer_direct_runtime_retry t.operation_store ~now:(t.now ())
              ~operation_id ~execution_digest ~continuation) |> Result.map fst in
          (match response, retry_wait with
           | Ok _, Some revalidate ->
             (* An idempotent defer may retain an older timestamp. Only bind
                a witness when this exact durable continuation was installed. *)
             (match run_operation_read t ~label:"bind direct retry wait witness"
                 (fun () -> Chat_operation_store.direct_runtime_retry t.operation_store ~operation_id) with
              | Ok (Some current) when current = continuation ->
                retry_waits := (operation_id, {retry=continuation; revalidate}, None) ::
                  List.filter (fun (id, _, _) -> not (Operation_id.equal id operation_id)) !retry_waits
              | Ok (Some _) | Ok None | Error _ -> ())
           | Ok _, None | Error _, _ -> ());
          (* A defer with no [not_before] is immediately claimable, and
             without this wake it waits for the next ambient event — the
             minutes-long stall this sleeper exists to remove. The cooling
             re-arm below only covers [not_before] in the future, so an
             immediate retry needs its own fuse. *)
          (match response with
           | Ok _ when continuation.Keeper_semantic_execution.not_before = None ->
             rearm_transient_retry_wake ()
           | Ok _ | Error _ -> ());
          rearm_cooling_retry_wake ();
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Resume_direct_runtime_retry {operation_id; observed}, resolve) ->
          let response = run_operation_command t ~label:"resume direct runtime continuation" (fun () ->
            Chat_operation_store.resume_direct_runtime_retry t.operation_store ~now:(t.now ())
              ~operation_id ~observed) |> Result.map fst in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Defer_direct_input_restart {operation_id; execution_digest; restart}, resolve) ->
          let response = run_operation_command t ~label:"defer direct input restart" (fun () ->
            Chat_operation_store.defer_direct_input_restart t.operation_store ~now:(t.now ())
              ~operation_id ~execution_digest ~restart) |> Result.map fst in
          (* The restart is claimable only from its earliest start. The wake
             that offers it again rides the same projection a cooling retry
             does, so a restart before that time also finds it. *)
          rearm_cooling_retry_wake ();
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Begin_direct_input_restart operation_id, resolve) ->
          let response = run_operation_command t ~label:"begin direct input restart" (fun () ->
            Chat_operation_store.begin_direct_input_restart t.operation_store ~now:(t.now ())
              ~operation_id) |> Result.map fst in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Direct_gate_bindings, resolve) ->
          let response = run_operation_read t ~label:"read unresolved direct Gate sources" (fun () ->
            Chat_operation_store.direct_gate_bindings t.operation_store) in
          Eio.Promise.resolve resolve response; loop state
        | Command (Reconcile_direct_gate_binding {operation_id; binding; waiting}, resolve) ->
          let response = run_operation_command t ~label:"confirm original direct Gate source" (fun () ->
            Chat_operation_store.reconcile_direct_gate_binding t.operation_store ~now:(t.now ())
              ~operation_id ~binding ~waiting) |> Result.map fst in
          Eio.Promise.resolve resolve response; loop state
        | Command (Direct_gate_waits, resolve) ->
          let response = run_operation_read t ~label:"read waiting direct Gate operations" (fun () ->
            Chat_operation_store.direct_gate_waits t.operation_store) in
          Eio.Promise.resolve resolve response; loop state
        | Command (Discharge_direct_gate {operation_id; obligation}, resolve) ->
          let response = run_operation_command t ~label:"record admitted Gate evidence" (fun () ->
            Chat_operation_store.discharge_direct_gate t.operation_store ~now:(t.now ()) ~operation_id ~obligation)
            |> Result.map fst in
          Eio.Promise.resolve resolve response; loop state
        | Command (Direct_gate_state operation_id, resolve) ->
          let response = run_operation_read t ~label:"read direct Gate wait" (fun () ->
            Chat_operation_store.direct_gate_state t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response; loop state
        | Command (Direct_gate_binding operation_id, resolve) ->
          let response = run_operation_read t ~label:"read unresolved Gate binding" (fun () ->
            Chat_operation_store.direct_gate_binding t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response; loop state
        | Command (Direct_gate_obligations operation_id, resolve) ->
          let response = run_operation_read t ~label:"read direct Gate obligations" (fun () ->
            Chat_operation_store.direct_gate_obligations t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response; loop state
        | Command (Defer_direct_gate_reconciliation {operation_id; execution_digest; binding; diagnostic}, resolve) ->
          let response = run_operation_command t ~label:"retain direct Gate reconciliation" (fun () ->
            Chat_operation_store.defer_direct_gate_reconciliation t.operation_store ~now:(t.now ())
              ~operation_id ~execution_digest ~binding ~diagnostic) |> Result.map fst in
          Eio.Promise.resolve resolve response; loop state
        | Command (Defer_direct_gate {operation_id; execution_digest; waiting}, resolve) ->
          let response = run_operation_command t ~label:"suspend direct Gate operation" (fun () ->
            Chat_operation_store.defer_direct_gate t.operation_store ~now:(t.now ())
              ~operation_id ~execution_digest ~waiting) |> Result.map fst in
          Eio.Promise.resolve resolve response; loop state
        | Command (Resolve_direct_gate {operation_id; resolution}, resolve) ->
          let response = run_operation_command t ~label:"resolve direct Gate obligation" (fun () ->
            Chat_operation_store.resolve_direct_gate t.operation_store ~now:(t.now ())
              ~operation_id ~resolution) |> Result.map fst in
          Eio.Promise.resolve resolve response;
          start_next_turn state shutdown_operation_id;
          loop state
        | Command (Resume_direct_gate {operation_id; waiting; resolution}, resolve) ->
          let response = run_operation_command t ~label:"resume direct Gate operation" (fun () ->
            Chat_operation_store.resume_direct_gate t.operation_store ~now:(t.now ())
              ~operation_id ~waiting ~resolution) |> Result.map fst in
          Eio.Promise.resolve resolve response; loop state
        | Command (Pause_and_interrupt {target; expected_control_token}, resolve) ->
          if Option.is_some shutdown_operation_id || (Keeper_owner_reducer.projection state).stopping then (
            Eio.Promise.resolve resolve (Error Owner_stopping);
            loop state)
          else
          let authorization =
            let open Result.Syntax in
            let* interrupt = exact_interrupt target in
            let* pending = match interrupt, target, expected_control_token with
            | Interrupt_not_current, Direct_operation operation_id, Some token
              when String.equal token (chat_control_token t)
                && Option.is_none (Atomic.get t.turn_in_flight)
                && Option.is_none (Atomic.get t.operation_projection).running_operation_id ->
              run_operation_read t ~label:"authorize exact pending admission stop" (fun () ->
                Chat_operation_store.get t.operation_store operation_id)
              |> Result.map (function
                | None | Some {Chat_operation.state = Queued; _} -> true
                | Some {Chat_operation.state = (Running _ | Succeeded _ | Failed _ | Cancelled _); _} -> false)
            | (Interrupt_not_current | Interrupt_settling | Interrupt_maintenance_running
              | Interrupt_held_by_autonomous_turn | Interrupt_now _),
              (Observed_turn _ | Direct_operation _), (Some _ | None) -> Ok false in
            Ok (interrupt, pending) in
          (match authorization with
           | Error error -> Eio.Promise.resolve resolve (Error error); loop state
           | Ok (Interrupt_not_current, false) ->
             Eio.Promise.resolve resolve (Ok
               (Interrupt_result (Operation_not_current { running_operation_id = (Atomic.get t.operation_projection).running_operation_id }), chat_control_token t));
             loop state
           | Ok
               ( ( Interrupt_now _ | Interrupt_settling
                 | Interrupt_maintenance_running | Interrupt_held_by_autonomous_turn
                 | Interrupt_not_current )
                 as interrupt
               , _ ) ->
             invalidate_chat_control t;
             let result = match interrupt with
               | Interrupt_not_current -> Pending_admission_paused
               | Interrupt_settling -> Interrupt_result Operation_settling
               | Interrupt_maintenance_running -> Interrupt_result Operation_maintenance_running
               | Interrupt_held_by_autonomous_turn ->
                 Interrupt_result Operation_slot_held_by_autonomous_turn
               | Interrupt_now interrupt -> Interrupt_result (signal_interrupt interrupt) in
             Eio.Promise.resolve resolve (Ok (result, chat_control_token t));
             loop state)
        | Command (Run_next_operation { operation_id; observed; priority_predecessors }, resolve) ->
          if not (turn_admission_open state) then (
            Eio.Promise.resolve resolve (Ok Run_next_paused);
            loop state)
          else
          let prioritized = reject_if_shutdown shutdown_operation_id (fun () ->
            reject_if_stopping state (fun () ->
              let open Result.Syntax in
              let* now = queue_cutoff () in
              run_operation_command t ~label:"prioritize next Keeper operation" (fun () ->
                match priority_predecessors with
                | None -> Chat_operation_store.move_queued_to_front
                    t.operation_store ~now ~operation_id
                | Some predecessors -> Chat_operation_store.move_queued_priority_cohort_to_front
                    t.operation_store ~now ~operation_id ~predecessors)
                |> Result.map (fun _ -> ()))) in
          (match prioritized with
           | Error error -> Eio.Promise.resolve resolve (Error error); loop state
           | Ok () ->
             let signalled, interrupt_error = match signal_exact observed with
               | Some Operation_interrupt_signalled -> true, None
               | Some (Operation_interrupt_failed detail) -> false, Some detail
               | Some ( Operation_not_current _ | Operation_settling
                      | Operation_maintenance_running | Operation_slot_held_by_autonomous_turn )
               | None -> false, None in
             contended_slot := Cs_operator_chose_chat;
             Eio.Promise.resolve resolve (Ok (Run_next_applied { signalled; interrupt_error }));
             start_next_turn state shutdown_operation_id;
             loop state)
        | Command (Submit_operation { operation_id; source; input }, resolve) ->
          let response = reject_if_shutdown shutdown_operation_id (fun () ->
            reject_if_stopping state (fun () -> submit_turn t ~operation_id ~source ~input)) in
          Eio.Promise.resolve resolve response;
          start_next_turn state shutdown_operation_id;
          loop state
        | Command (Submit_connector_operation {operation_id; source; input; offer}, resolve) ->
          let response = reject_if_shutdown shutdown_operation_id (fun () ->
            reject_if_stopping state (fun () -> submit_channel t ~operation_id ~source ~input (`Native offer))) in
          Eio.Promise.resolve resolve response;
          (match response with
           | Ok (Ordinary_turn _) -> start_next_turn state shutdown_operation_id
           | Ok (Channel_fork _) | Error _ -> ());
          loop state
        | Command (Submit_interactive_operation {operation_id; source; input; intent}, resolve) ->
          let current = String.equal intent.control_token (chat_control_token t) in
          let permitted = current && turn_admission_open state in
          let result = reject_if_shutdown shutdown_operation_id (fun () ->
            reject_if_stopping state (fun () -> submit_turn t ~operation_id ~source ~input)) in
          (match result with
           | Error error -> Eio.Promise.resolve resolve (Error error); loop state
           | Ok acceptance ->
             let existing = acceptance.existing in
             let outcome = if existing then Replayed else if not current then Stale_control else if not permitted then Paused else Applied in
             let interrupt = match outcome with
               | Applied -> signal_exact intent.target
               | Stale_control | Paused | Replayed -> None in
             (* A message that interrupted the running turn is the operator
                ending that turn for chat. One that interrupted nothing -- no
                target, or a target that is not the running turn, as the
                dashboard's Steer names its own queued message -- only joins
                the queue, which keeps its order. *)
             (match interrupt with
              | Some Operation_interrupt_signalled -> contended_slot := Cs_operator_chose_chat
              | Some ( Operation_not_current _ | Operation_settling | Operation_maintenance_running
                     | Operation_slot_held_by_autonomous_turn | Operation_interrupt_failed _ )
              | None -> ());
             let receipt = {outcome; chat_control_token = chat_control_token t; interrupt; resumed = false} in
             Eio.Promise.resolve resolve (Ok (acceptance, receipt));
             start_next_turn state shutdown_operation_id;
             loop state)
        | Command (List_queued_operations { after_sequence; limit }, resolve) ->
          let response =
            run_operation_read t ~label:"list queued Keeper chat operations" (fun () ->
              Chat_operation_store.list_queued
                t.operation_store
                ~after_sequence
                ~limit)
          in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Edit_queued_operation { operation_id; input }, resolve) ->
          let response =
            reject_if_stopping state (fun () ->
              run_operation_command t ~label:"edit queued Keeper chat operation" (fun () ->
                Chat_operation_store.edit_queued
                  t.operation_store
                  ~operation_id
                  ~input)
              |> Result.map fst)
          in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Move_queued_operation_to_end operation_id, resolve) ->
          let response =
            reject_if_stopping state (fun () ->
              let open Result.Syntax in
              let* now = queue_cutoff () in
              run_operation_command
                t
                ~label:"move queued Keeper chat operation to end"
                (fun () ->
                   Chat_operation_store.move_queued_to_end
                     t.operation_store ~now
                     ~operation_id)
              |> Result.map fst)
          in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Cancel_queued_operation operation_id, resolve) ->
          (match reject_if_stopping state (fun () -> waits_for_publishing_child operation_id) with
           | Ok true -> after_child (fun () -> Eio.Promise.resolve resolve (cancel_queued operation_id))
           | Ok false -> Eio.Promise.resolve resolve (cancel_queued operation_id)
           | Error error -> Eio.Promise.resolve resolve (Error error));
          loop state
        | Command (Stop_matching_operations { matches; authorize }, resolve) ->
          let response = reject_if_shutdown shutdown_operation_id (fun () ->
            reject_if_stopping state (fun () ->
              stop_matching_operations ~matches ~authorize ~exact_interrupt)) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Batch_operations operation_id, resolve) ->
          let response = run_operation_read t ~label:"read shared chat execution" (fun () ->
            Chat_operation_store.batch_operations t.operation_store ~operation_id) in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Claim_next_operation caller, resolve) ->
          let response =
            reject_if_shutdown shutdown_operation_id (fun () ->
              reject_if_stopping state (fun () ->
                if not (turn_admission_open state && may_claim caller)
                then Ok None
                else
                  (* Another submission can reach the queue before the timer.
                     Use one cutoff so a retry cannot become due between
                     checking its live wait and selecting the next operation. *)
                  let open Result.Syntax in
                  let* claim_at = queue_cutoff () in
                  run_operation_command
                    t
                    ~label:"claim next Keeper chat operation"
                    (fun () ->
                       Chat_operation_store.claim_next
                         ~may_start:(Keeper_fork_order.may_start ~base_path:t.base_path ~keeper:t.keeper_name
                           ~meta:(Keeper_owner_reducer.projection state).meta ~unavailable:ignore)
                         ~batch:Keeper_chat_operation_batch.select
                         t.operation_store
                         ~now:claim_at)
                  |> Result.map fst))
          in
          (match caller, response with
           | Some _, Ok (Some operation) ->
             publishing_chat_operation := Some operation.Chat_operation.operation_id
           | None, _ | Some _, (Ok None | Error _) -> ());
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Succeed_running_operation { operation_id; outcome_ref }, resolve) ->
          let response =
            run_operation_command t ~label:"succeed running Keeper chat operation" (fun () ->
              Chat_operation_store.succeed_running
                t.operation_store
                ~now:(t.now ())
                ~operation_id
                ~outcome_ref)
            |> Result.map fst
          in
          Eio.Promise.resolve resolve response;
          loop state
        | Command (Observe_runtime_retry_waits, resolve) ->
          let response =
            let open Result.Syntax in
            let* () = recover_operation_availability t in
            revalidate_retry_waits () in
          Eio.Promise.resolve resolve (Result.map (fun _ -> ()) response);
          (match response with
           | Error _ -> retry_cooling_observation ()
           | Ok changed ->
             let projection = Atomic.get t.operation_projection in
             let due = match projection.next_runtime_retry_wake with
               | Some deadline -> deadline <= t.now ()
               | None -> false in
             (* Recovery can publish an already-claimable retry and remove its
                expired deadline from the next-wake projection. Drain inline
                instead of calling [notify t Wake_operation_drain], which
                blocks inside this sole consumer loop under [Eio.Cancel.protect]
                if the bounded mailbox is full. *)
             if Keeper_fork_laws.retry_observation projection.channel_observation_due due changed
                 projection.has_claimable_queued then (
               let refresh =
                 run_operation_command t ~label:"refresh Keeper operation readiness"
                   (fun () -> Ok ())
               in
               start_next_turn state shutdown_operation_id;
               match refresh with
               | Ok _ -> rearm_cooling_retry_wake ()
               | Error _ -> retry_cooling_observation ())
             else rearm_cooling_retry_wake ());
          loop state
        | Command (Wake_operation_drain, resolve) ->
          (* Retry deadlines change readiness without a store mutation. Publish
             before attempting a claim, even while an autonomous turn owns the
             slot, so its next safe boundary can see the ready successor. *)
          let response =
            let open Result.Syntax in
            let* () = recover_operation_availability t in
            let* _ = revalidate_retry_waits () in
            run_operation_command t ~label:"refresh Keeper operation readiness"
              (fun () -> Ok ())
            |> Result.map (fun _ -> ())
          in
          Eio.Promise.resolve resolve response;
          start_next_turn state shutdown_operation_id;
          (* The wake that just fired may have been the earliest of several
             cooling retries; arm the next one only after a fresh projection.
             A failed refresh must not re-arm an expired cached deadline. *)
          (match response with
           | Ok () -> rearm_cooling_retry_wake ()
           | Error _ -> retry_cooling_observation ());
          loop state
        | Command (Begin_shutdown { operation_id }, resolve) ->
          (match shutdown_operation_id with
           | None ->
             publish_shutdown_operation_id t (Some operation_id);
             Eio.Promise.resolve
               resolve
               (Ok (Shutdown_reserved (shutdown_reservation t operation_id)));
             (* A parked autonomous turn hears the reservation now. *)
             start_next_turn state (Some operation_id);
             loop state
           | Some existing ->
             Eio.Promise.resolve
               resolve
               (Ok
                  (Shutdown_already_reserved
                     (shutdown_reservation t existing)));
             loop state)
        | Command (Rollback_shutdown { operation_id }, resolve) ->
          (match shutdown_operation_id with
           | None ->
             Eio.Promise.resolve resolve (Ok Shutdown_not_reserved);
             loop state
           | Some existing
             when Keeper_shutdown_types.Operation_id.equal existing operation_id ->
             publish_shutdown_operation_id t None;
             Eio.Promise.resolve resolve (Ok Shutdown_rolled_back);
             start_next_turn state None;
             loop state
           | Some existing ->
             Eio.Promise.resolve resolve (Ok (Shutdown_reserved_by_other existing));
             loop state)
        | Command (Restore_shutdown { operation_id }, resolve) ->
          (match shutdown_operation_id with
           | None ->
             publish_shutdown_operation_id t (Some operation_id);
             Eio.Promise.resolve resolve (Ok Shutdown_restored);
             start_next_turn state (Some operation_id);
             loop state
           | Some existing
             when Keeper_shutdown_types.Operation_id.equal existing operation_id ->
             Eio.Promise.resolve resolve (Ok Shutdown_already_restored);
             loop state
           | Some existing ->
             Eio.Promise.resolve resolve (Ok (Shutdown_restore_conflict existing));
             loop state)
        | Command
            ( Transition_shutdown { from_operation_id; to_operation_id }
            , resolve ) ->
          let result, next_shutdown_operation_id =
            match shutdown_operation_id, to_operation_id with
            | Some existing, _
              when Keeper_shutdown_types.Operation_id.equal
                     existing
                     from_operation_id ->
              Shutdown_transition_applied, to_operation_id
            | None, None -> Shutdown_transition_already_applied, None
            | Some existing, Some successor
              when Keeper_shutdown_types.Operation_id.equal existing successor ->
              Shutdown_transition_already_applied, shutdown_operation_id
            | None, Some successor -> Shutdown_transition_applied, Some successor
            | Some existing, _ ->
              Shutdown_transition_reserved_by_other existing, shutdown_operation_id
          in
          publish_shutdown_operation_id t next_shutdown_operation_id;
          Eio.Promise.resolve resolve (Ok result);
          (* Without a reservation the next turn may start; with one, only a
             parked autonomous turn hears it. *)
          start_next_turn state next_shutdown_operation_id;
          loop state
        | Command (Await_idle_after_shutdown, resolve) ->
          if Option.is_some (Atomic.get t.turn_in_flight)
          then (
            t.shutdown_idle_waiters := resolve :: !(t.shutdown_idle_waiters);
            loop state)
          else (
            Eio.Promise.resolve resolve (Ok ());
            loop state)
        | Command (Offer_autonomous_turn { offer; run }, resolve) ->
          (match autonomous_refusal state shutdown_operation_id, !parked_autonomous with
           | Some answer, (Some _ | None) ->
             Eio.Promise.resolve resolve (Result.map (fun block -> Autonomous_busy block) answer)
           | None, Some _ ->
             (* One heartbeat lane offers for a Keeper, and it waits for its
                offer's answer before it offers again. A second offer while one
                is parked is answered busy rather than queued behind it. *)
             Eio.Promise.resolve resolve
               (Ok (Autonomous_busy (Turn_busy (Atomic.get t.turn_in_flight))))
           | None, None ->
             (* Still parked after this means another turn holds the slot; the
                request waits for its line's turn. *)
             parked_autonomous := Some (Parked_autonomous_turn { offer; run; resolve });
             start_next_turn state shutdown_operation_id);
          loop state
        | Command (Withdraw_autonomous_turn offer, resolve) ->
          (* The offering fiber was cancelled and no longer waits for an
             answer, so its parked turn must not start. A turn that already
             started keeps running, as any turn whose requester left does. *)
          (match !parked_autonomous with
           | Some (Parked_autonomous_turn { offer = parked_offer; _ })
             when Int.equal parked_offer offer ->
             parked_autonomous := None
           | Some (Parked_autonomous_turn _) | None -> ());
          Eio.Promise.resolve resolve (Ok ());
          loop state
        | Command (Run_maintenance_if_idle { defer_to_chat; run }, resolve) ->
          (match shutdown_operation_id with
           | Some operation_id ->
             Eio.Promise.resolve
               resolve
               (Ok (Autonomous_busy (Shutdown_requested operation_id)))
           | None ->
             (match reject_if_stopping state (fun () -> Ok ()) with
              | Error error ->
                Eio.Promise.resolve resolve (Error error)
              | Ok () ->
                (match Atomic.get t.turn_in_flight with
                 | Some in_flight ->
                   Eio.Promise.resolve
                     resolve
                     (Ok (Autonomous_busy (Turn_busy (Some in_flight))))
                 | None when defer_to_chat ->
                   ignore (recover_operation_availability t : (unit, error) result);
                   let inventory = Atomic.get t.operation_projection in
                   if inventory.store_unavailable || inventory.queued_count > 0
                      || Option.is_some inventory.running_operation_id then
                     Eio.Promise.resolve resolve (Ok (Autonomous_busy (Turn_busy None)))
                   else start_owned_turn ~lane:Maintenance ~run ~resolve
                 | None -> start_owned_turn ~lane:Maintenance ~run ~resolve)));
          loop state
        | Command (Child_finished completion, resolve) ->
          let result =
            match completion with
            | Operation_child_finished { execution; ended } ->
              let claimed_operation_id = !publishing_chat_operation in
              (* The child ignores this result and the row stays Running, so
                 a refused settlement is otherwise invisible until store
                 recovery or the next boot settles it. *)
              let settled = finish_operation_child claimed_operation_id execution ~ended in
              (match settled with
               | Error error as failed ->
                 Log.Keeper.error ~keeper_name:t.keeper_name
                   "chat operation settlement refused operation=%s: %s"
                   (match claimed_operation_id with
                    | Some operation_id -> Chat_operation.Operation_id.to_string operation_id
                    | None -> "unclaimed")
                   (error_to_string error);
                 failed
               | Ok () ->
                 let operations = match claimed_operation_id with
                   | None -> Ok []
                   | Some operation_id -> run_operation_read t
                       ~label:"read accepted batch settlement" (fun () ->
                         Chat_operation_store.batch_operations t.operation_store ~operation_id) in
                 (match operations with
                  | Error error ->
                    Log.Keeper.error ~keeper_name:t.keeper_name
                      "chat operation projection pending: %s" (error_to_string error)
                  | Ok operations ->
                    let accepted = match operations with
                      | [] -> Some execution
                      | first :: _ ->
                        match first.Chat_operation.state with
                        | Failed { failure; _ } ->
                          (* The store owns the verdict. Only the child that
                             produced this failure can supply its turn notice. *)
                          let issue = match execution with
                            | Operation_failed failed when failed.kind = failure.kind -> failed.issue
                            | Operation_failed _ | Operation_succeeded _ | Operation_deferred -> None
                          in
                          Some (Operation_failed
                            { kind = failure.kind; detail = failure.detail; issue
                            ; outcome_ref = failure.outcome_ref })
                        | Succeeded {outcome_ref;_} -> Some (Operation_succeeded {outcome_ref})
                        | Queued | Cancelled _ -> Some Operation_deferred
                        | Running _ -> None in
                    (match operation_runner, accepted with
                     | None, _ | Some _, None -> ()
                     | Some runner, Some execution ->
                       (try runner.on_execution_settled ~keeper_name:t.keeper_name
                          ~claimed_operation_id ~operations ~execution
                        with
                        | Eio.Cancel.Cancelled _ as exn -> raise exn
                        | exn -> Log.Keeper.error ~keeper_name:t.keeper_name
                            "operation projection raised: %s" (Printexc.to_string exn))));
                 Ok ())
            | Autonomous_child_finished { outcome; resolve = autonomous_resolve } ->
              let response =
                match outcome with
                | Ok value -> Ok (Autonomous_ran value)
                | Error (exn, backtrace) -> Ok (Autonomous_raised (exn, backtrace))
              in
              Eio.Promise.resolve autonomous_resolve response;
              Ok ()
          in
          publishing_chat_operation := None;
          let pending_cancels = List.rev !cancels_after_child in
          cancels_after_child := [];
          List.iter (fun finish -> finish ()) pending_cancels;
          publish_turn_in_flight t None;
          Eio.Promise.resolve resolve result;
          let stopping_waiters = List.rev !(t.stopping_waiters) in
          t.stopping_waiters := [];
          List.iter (fun waiter -> Eio.Promise.resolve waiter result) stopping_waiters;
          let shutdown_idle_waiters = List.rev !(t.shutdown_idle_waiters) in
          t.shutdown_idle_waiters := [];
          List.iter
            (fun waiter -> Eio.Promise.resolve waiter result)
            shutdown_idle_waiters;
          start_next_turn state shutdown_operation_id;
          loop state
        | Command (Begin_stopping, resolve) ->
          let transition = Keeper_owner_reducer.begin_stopping state in
          (match apply_transition t store state transition with
           | Error (state, error) ->
             Eio.Promise.resolve resolve (Error error);
             loop state
           | Ok state ->
             (* A parked autonomous turn hears that the Owner is stopping. *)
             start_next_turn state shutdown_operation_id;
             if Option.is_some (Atomic.get t.turn_in_flight)
             then (
               t.stopping_waiters := resolve :: !(t.stopping_waiters);
               Option.iter
                 (fun cancel ->
                    try cancel.stop () with
                    | Invalid_argument _ -> ())
                 (Atomic.get t.child_cancel))
             else Eio.Promise.resolve resolve (Ok ());
             loop state)
    in
    (* What the restart settlement released. The registry holds its pool lock
       while [start] runs, so the removal belongs to this fiber rather than to
       [start], and it never waits for a session lock. *)
    release_committed_checkpoints ~keeper_name ~session_root t.operation_store;
    start_next_turn initial_state None;
    (* The defer-time wake died with the previous process; re-arm it inside
       this Keeper's bulkhead switch. *)
    rearm_cooling_retry_wake ();
    (* Cancellation reaches the drain at its [Stream.take]. Whatever the
       reason, the loop is the owner's only reader, so leaving it means no
       queued or future command will be answered. *)
    match loop initial_state with
    | value ->
      mark_no_longer_answering ();
      value
    | exception exn ->
      mark_no_longer_answering ();
      raise exn)
    in
    (try ignore (run_keeper_bulkhead ()) with
     | Eio.Cancel.Cancelled _ as exn ->
       (* Re-raise parent/server shutdown cancellation; contain only
          keeper-local cancellations so sibling Keepers stay alive. *)
       (match Eio.Fiber.check () with
        | () ->
          mark_no_longer_answering ();
          Log.Keeper.error ~keeper_name
            "keeper_owner bulkhead contained local cancellation: %s"
            (Printexc.to_string exn);
          Option.iter
            (fun f ->
               try f t exn with
               | Eio.Cancel.Cancelled _ as cancelled ->
                 (match Eio.Fiber.check () with
                  | () ->
                    Log.Keeper.error ~keeper_name
                      "keeper_owner bulkhead fault observer cancelled locally: %s"
                      (Printexc.to_string cancelled)
                  | exception (Eio.Cancel.Cancelled _) -> raise cancelled)
               | cb_exn ->
                 Log.Keeper.error ~keeper_name
                   "keeper_owner bulkhead fault observer failed: %s"
                   (Printexc.to_string cb_exn))
            on_bulkhead_fault
        | exception (Eio.Cancel.Cancelled _) ->
          mark_no_longer_answering ();
          raise exn)
     | exn ->
       mark_no_longer_answering ();
       Log.Keeper.error ~keeper_name
         "keeper_owner bulkhead isolated fault (server and sibling keepers unaffected): %s"
         (Printexc.to_string exn);
       Option.iter
         (fun f ->
            try f t exn with
            | Eio.Cancel.Cancelled _ as cancelled ->
              (match Eio.Fiber.check () with
               | () ->
                 Log.Keeper.error ~keeper_name
                   "keeper_owner bulkhead fault observer cancelled locally: %s"
                   (Printexc.to_string cancelled)
               | exception (Eio.Cancel.Cancelled _) -> raise cancelled)
            | cb_exn ->
              Log.Keeper.error ~keeper_name
                "keeper_owner bulkhead fault observer failed: %s"
                (Printexc.to_string cb_exn))
         on_bulkhead_fault);
    `Stop_daemon);
  Ok t))
;;

let start
      ~sw
      ~base_path
      ~store
      ~operation_store_path
      ~session_root
      ~now
      ~operation_runner
      ~keeper_name
      ~initial_meta
  =
  start_impl
    ~on_bulkhead_fault:None
    ~sw
    ~base_path
    ~store
    ~operation_store_path
    ~session_root
    ~now
    ~operation_runner
    ~keeper_name
    ~initial_meta
;;

let start_supervised
      ~on_bulkhead_fault
      ~sw
      ~base_path
      ~store
      ~operation_store_path
      ~session_root
      ~now
      ~operation_runner
      ~keeper_name
      ~initial_meta
  =
  start_impl
    ~on_bulkhead_fault:(Some on_bulkhead_fault)
    ~sw
    ~base_path
    ~store
    ~operation_store_path
    ~session_root
    ~now
    ~operation_runner
    ~keeper_name
    ~initial_meta
;;

let exact_projection t = request t Exact_projection
let apply_meta t command = request t (Apply_meta (command,None))
let create_from_input_birth t meta seed =
  request t (Apply_meta (Keeper_owner_reducer.Create meta,Some seed))
let enter_direct_preparation t ~operation_id ~execution_digest =
  match Keeper_turn_preview_owner.current () with
  | Some child -> request t (Enter_direct_preparation {operation_id;execution_digest;child})
  | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "official dispatch admission requires an inherited executing child"))
let direct_preparation_wait t ~operation_id = request t (Direct_preparation_wait operation_id)
let wait_direct_preparation t ~operation_id ~execution_digest ~observed ~failure =
  match Keeper_turn_preview_owner.current () with
  | Some child -> request t (Wait_direct_preparation {operation_id;execution_digest;observed;failure;child})
  | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "preparation waiting requires an inherited executing child"))
let retry_direct_preparation t ~operation_id ~expected_revision ~execution_digest =
  request t (Retry_direct_preparation {operation_id;expected_revision;execution_digest})
let direct_checkpoint t ~operation_id = request t (Direct_checkpoint operation_id)
let defer_direct_checkpoint ?(receipt_waits = []) t ~operation_id ~execution_digest ~checkpoint =
  request t (Defer_direct_checkpoint {operation_id; execution_digest; checkpoint; receipt_waits})

let receipt_arrived t ~request_id ~resolution =
  request t (Receipt_arrived {request_id; resolution})
let settle_lost_receipt t ~request_id ~retain = request t (Settle_lost_receipt {request_id; retain})
let direct_input_wait t ~operation_id = request t (Direct_input_wait operation_id)
let direct_input_restart t ~operation_id = request t (Direct_input_restart operation_id)
let defer_direct_input_wait t ~operation_id ~request:visible_request =
  match Keeper_turn_preview_owner.current () with
  | Some child -> request t (Defer_direct_input_wait {operation_id;child;request=visible_request})
  | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "input waiting requires an inherited executing child"))
let direct_native_call t ~operation_id = request t (Direct_native_call operation_id)
let native_call_writer t ~call_id = request t (Native_call_writer call_id)
let input_child_request t writer change =
  match Keeper_turn_preview_owner.current () with
  | Some caller when Keeper_interrupt_token.equal caller writer.input_child ->
    request t (Advance_input_checkpoint (writer, change))
  | Some _ | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "input publication caller does not own the captured child"))
let current_input_checkpoint t = request t Current_input_checkpoint
let begin_history_clear t =
  match Keeper_turn_preview_owner.current () with
  | Some caller -> request t (Begin_history_clear caller)
  | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "history clear admission requires an inherited maintenance child"))
let history_clear_authority writer = writer.clear_authority
let commit_history_clear t ~writer ~receipt =
  match Keeper_turn_preview_owner.current () with
  | Some caller when Keeper_interrupt_token.equal caller writer.clear_child ->
    request t (Commit_history_clear (writer,receipt))
  | Some _ | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "history clear publication requires its inherited maintenance child"))
let begin_input_checkpoint t ~trace_id =
  match Keeper_turn_preview_owner.current () with
  | Some caller -> request t (Begin_input_checkpoint (trace_id, caller))
  | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "input writer capture requires an inherited executing child"))
let input_checkpoint_reference writer = writer.input_reference
let input_checkpoint t ~trace_id = request t (Input_checkpoint trace_id)
let advance_autonomous_input_checkpoint ?(allow_turn_reset = false) t ~writer ~checkpoint =
  input_child_request t writer (Autonomous_input {checkpoint; allow_turn_reset})
let advance_direct_input_checkpoint ?(allow_turn_reset = false) t ~writer ~operation_id ~execution_digest ~call_id ~observed ~checkpoint =
  input_child_request t writer (Direct_input {operation_id;execution_digest;call_id;observed;checkpoint;allow_turn_reset})
let bind_retired_input_cut t ~writer ~operation_id ~execution_digest ~observed ~call ~cut =
  match Keeper_turn_preview_owner.current () with
  | Some caller when Keeper_interrupt_token.equal caller writer.input_child ->
    request t (Bind_retired_input_cut (writer,{operation_id;execution_digest;observed;call;cut}))
  | Some _ | None -> Error (Operation_rejected (Chat_operation_store.Invalid_input
      "input history cut requires its inherited Owner child"))
let bind_direct_native_call t ~operation_id ~execution_digest ~observed ~call =
  request t (Update_direct_native_call {operation_id; execution_digest; change=Keeper_native_call.Bind {observed; call}})
let checkpoint_direct_native_call t ~operation_id ~execution_digest ~call_id ~observed ~checkpoint =
  request t (Update_direct_native_call {operation_id; execution_digest; change=Keeper_native_call.Checkpoint {call_id; observed; checkpoint}})
let terminal_direct_native_call t ~operation_id ~execution_digest ~call_id ~disposition =
  request t (Update_direct_native_call {operation_id; execution_digest; change=Keeper_native_call.Terminal {call_id; disposition}})
let resume_direct_checkpoint t ~operation_id ~observed =
  request t (Resume_direct_checkpoint {operation_id; observed})

let direct_runtime_retry t ~operation_id = request t (Direct_runtime_retry operation_id)
let defer_direct_runtime_retry ?retry_wait t ~operation_id ~execution_digest ~continuation =
  request t (Defer_direct_runtime_retry {operation_id; execution_digest; continuation; retry_wait})
let resume_direct_runtime_retry t ~operation_id ~observed =
  request t (Resume_direct_runtime_retry {operation_id; observed})
let defer_direct_input_restart t ~operation_id ~execution_digest ~restart =
  request t (Defer_direct_input_restart {operation_id; execution_digest; restart})
let begin_direct_input_restart t ~operation_id = request t (Begin_direct_input_restart operation_id)

let exact_operation t operation_id = request t (Exact_operation operation_id)

let operations_beginning_with t ~prefix ~counted =
  request t (Operations_beginning_with { prefix; counted })

let failed_operations_at_start t = t.failed_at_start
let complete_restart_settlement t ~prior_writers ~journal_terminal =
  request t (Complete_restart_settlement (prior_writers, journal_terminal))
let pause_and_interrupt ?expected_control_token t target = request t (Pause_and_interrupt {target; expected_control_token})
let interrupt_turn = pause_and_interrupt
let run_next_operation ?priority_predecessors t ~operation_id ~observed =
  request t (Run_next_operation { operation_id; observed; priority_predecessors })

let wake_operation_drain t = request t Wake_operation_drain

let submit_interactive_operation t ~operation_id ~source ~input ~intent =
  request t (Submit_interactive_operation {operation_id; source; input; intent})

let submit_connector_operation t ~operation_id ~source ~input ~offer =
  request t (Submit_connector_operation {operation_id;source;input;offer})
;;

let submit_operation t ~operation_id ~source ~input =
  request t (Submit_operation { operation_id; source; input })
;;

let list_queued_operations t ~after_sequence ~limit =
  request t (List_queued_operations { after_sequence; limit })
;;

let edit_queued_operation t ~operation_id ~input =
  request t (Edit_queued_operation { operation_id; input })
;;

let move_queued_operation_to_end t operation_id =
  request t (Move_queued_operation_to_end operation_id)
;;

let cancel_queued_operation t operation_id = request t (Cancel_queued_operation operation_id)
let begin_operation_stop t ~matches ~authorize =
  request t (Stop_matching_operations { matches; authorize })
;;

let await_operation_stop = function
  | Decided result -> Ok result
  | After_child (response, closed) -> await_response ~closed response
;;

let batch_operations t operation_id = request t (Batch_operations operation_id)
let claim_next_operation t = request t (Claim_next_operation None)

let succeed_running_operation t ~operation_id ~outcome_ref =
  request t (Succeed_running_operation { operation_id; outcome_ref })
;;

let run_autonomous_turn t run =
  let offer = Atomic.fetch_and_add t.autonomous_offers 1 in
  match request t (Offer_autonomous_turn { offer; run }) with
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (* The offer may still be parked. Withdraw it so the Owner does not start
       a turn nobody waits for; the handover itself is protected. *)
    let backtrace = Printexc.get_raw_backtrace () in
    notify t (Withdraw_autonomous_turn offer);
    Printexc.raise_with_backtrace exn backtrace
  | Error _ as error -> error
  | Ok (Autonomous_ran value) -> Ok (`Ran value)
  | Ok (Autonomous_busy block) -> Ok (`Busy block)
  | Ok (Autonomous_raised (Stop_active_child, _)) -> Error Owner_stopping
  | Ok (Autonomous_raised (exn, _))
    when Keeper_registry_types.is_operator_interrupt exn ->
    (* [interrupt] fails the child switch, so [Switch.run] raises this even
       after the turn body caught it and returned. The chat child turns the
       same exception into a Turn_cancelled settlement; here it used to
       escape into the keepalive fiber, and the registry recorded a crash
       and restarted the Keeper for an operator's message. *)
    Ok `Interrupted
  (* A [Cancelled] arriving here came from the server root switch, which is
     also this fiber's ancestor: [pool.sw] is the switch [bin/main_eio.ml]
     fails on shutdown, and the HTTP listener and its per-connection switches
     hang off the same root. [Cancel.cancel] walks that tree in one recursion
     (eio [cancel.ml:134-146]), so by the time the child's outcome gets here
     this fiber is cancelled too and re-raising is the consistent answer --
     [Eio.Fiber.check ()] would raise the same way.

     That holds only while every caller shares the root. [cancel_child] skips
     a protected context ([cancel.ml:145]), so wrapping a call to this
     function in [Eio.Cancel.protect] would leave the caller running while
     the owner is cancelled, and this line would then raise a cancellation
     the caller's own context never produced. Nothing in the types prevents
     that; this comment is the only thing that does. *)
  | Ok (Autonomous_raised (exn, backtrace)) ->
    Printexc.raise_with_backtrace exn backtrace
;;

(* Maintenance is not interruptible ([Interrupt_maintenance_running]), so an
   operator interrupt reaching this lane is not a translated outcome. *)
let run_maintenance_if_idle ?(defer_to_chat = false) t run =
  match request t (Run_maintenance_if_idle { defer_to_chat; run }) with
  | Error _ as error -> error
  | Ok (Autonomous_ran value) -> Ok (`Ran value)
  | Ok (Autonomous_busy block) -> Ok (`Busy block)
  | Ok (Autonomous_raised (Stop_active_child, _)) -> Error Owner_stopping
  (* Same reasoning as the autonomous lane above, and the same way to break
     it: the four callers of this function all sit under the server root
     switch, so a cancellation that reached the owner reached them too. A
     caller wrapped in [Eio.Cancel.protect] would not be, and this line would
     hand it a cancellation its own context never produced. *)
  | Ok (Autonomous_raised (exn, backtrace)) ->
    Printexc.raise_with_backtrace exn backtrace
;;

let respond_direct_input_wait t ~net ~operation_id ~observed ~response =
  let invalid detail = Error (Response_owner_error (Operation_rejected (Chat_operation_store.Invalid_input detail))) in
  let run () =
    let open Result.Syntax in
    let* child = match Keeper_turn_preview_owner.current () with
      | Some child -> Ok child | None -> invalid "response has no inherited maintenance child" in
    let* writer = request t (Begin_direct_input_response {operation_id;observed;child})
      |> Result.map_error (fun error -> Response_owner_error error) in
    let* plan = Keeper_input_wait_response.prepare_installation ~net ~authority:writer.response_authority ~response
      |> Result.map_error (fun error -> Response_installation_error error) in
    let* () = request t (Prepare_direct_input_response (writer,plan))
      |> Result.map_error (fun cause -> Response_intent_error
        {prepared_intent=Keeper_input_wait_response.planned_intent plan;cause}) in
    let* receipt = Keeper_input_wait_response.install plan
      |> Result.map_error (fun error -> Response_installation_error error) in
    request t (Commit_direct_input_response (writer,receipt))
      |> Result.map_error (fun cause -> Response_commit_unconfirmed
        {installed_checkpoint=Keeper_input_wait_response.installed_checkpoint receipt;cause}) in
  match run_maintenance_if_idle t run with
  | Error error -> Error (Response_owner_error error)
  | Ok (`Busy block) -> Ok (`Busy block)
  | Ok (`Ran (Error _ as error)) -> error
  | Ok (`Ran (Ok ())) -> Ok `Accepted
;;

let begin_shutdown t ~operation_id = request t (Begin_shutdown { operation_id })
let rollback_shutdown t ~operation_id = request t (Rollback_shutdown { operation_id })
let restore_shutdown t ~operation_id = request t (Restore_shutdown { operation_id })

let transition_shutdown t ~from_operation_id ~to_operation_id =
  request t (Transition_shutdown { from_operation_id; to_operation_id })
;;

let await_idle_after_shutdown t = request t Await_idle_after_shutdown

let begin_stopping t = request t Begin_stopping

module For_testing = struct
  let mailbox_depth t = Eio.Stream.length t.mailbox
  let enqueue_unless_closed = enqueue_unless_closed
  let commit_metadata_transition ~base_path ~keeper_name store transition =
    commit
      ~on_uncertain:
        (observe_uncertain_write ~unsettled:(Atomic.make false) ~base_path ~keeper_name
           ~moves_roster:(creates_or_removes_meta transition.Keeper_owner_reducer.persistence))
      store
      transition

  let observe_state_changes ~sw observer =
    let previous = Atomic.get state_change_observer in
    (* Keep the installed observer and restore it with this test switch. The
       additional callback only resolves a test promise; it must not yield. *)
    install_state_change_observer (fun () ->
      Fun.protect ~finally:observer previous);
    Eio.Switch.on_release sw (fun () -> install_state_change_observer previous)
end

let direct_gate_state t ~operation_id = request t (Direct_gate_state operation_id)
let direct_gate_obligations t ~operation_id = request t (Direct_gate_obligations operation_id)
let defer_direct_gate t ~operation_id ~execution_digest ~waiting =
  request t (Defer_direct_gate {operation_id; execution_digest; waiting})
let resolve_direct_gate t ~operation_id ~resolution = request t (Resolve_direct_gate {operation_id; resolution})
let resume_direct_gate t ~operation_id ~waiting ~resolution = request t (Resume_direct_gate {operation_id; waiting; resolution})

let direct_gate_waits t = request t Direct_gate_waits
let discharge_direct_gate t ~operation_id ~obligation = request t (Discharge_direct_gate {operation_id; obligation})

let defer_direct_gate_reconciliation t ~operation_id ~execution_digest ~binding ~diagnostic =
  request t (Defer_direct_gate_reconciliation {operation_id; execution_digest; binding; diagnostic})

let direct_gate_binding t ~operation_id = request t (Direct_gate_binding operation_id)

let direct_gate_bindings t = request t Direct_gate_bindings
let reconcile_direct_gate_binding t ~operation_id ~binding ~waiting =
  request t (Reconcile_direct_gate_binding {operation_id; binding; waiting})
