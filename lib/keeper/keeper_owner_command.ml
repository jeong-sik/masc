(* What the Owner's mailbox carries: the commands, what each one answers, and
   when. Only the Owner's own modules send or read a command; everyone else
   calls {!Keeper_owner}. *)

module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id

(* A live dependency observation of a cooling retry. It must not yield. The
   Owner evaluates it only while the exact durable retry is still current, and
   [next_wait] becomes authoritative only after the replacement commits. A
   process restart discards these witnesses and keeps the persisted retry
   deadline. *)
type runtime_retry_revalidation =
  | Keep_retry_wait
  | Update_retry_wait of
      { replacement : Keeper_semantic_execution.runtime_retry
      ; next_wait : runtime_retry_wait
      }
and runtime_retry_wait = now:float -> observed:Keeper_semantic_execution.runtime_retry ->
  (runtime_retry_revalidation, string) result

(* Whether every process that wrote this Owner's stored native calls has
   exited. Only the registry can say [Prior_writers_exited]: it gives it to the
   first pool installed for a base path in this process image, because the base
   path lease admits a process only after the previous holder exited. *)
type prior_writers =
  | Prior_writers_exited
  | Prior_writers_unproven

(* Whether code that may still be running could write an active native call's
   execution. [Writer_exited]: the call was Active in the store when this Owner
   started, restart settlement completed under [Prior_writers_exited] without
   closing it, and no claim in this process has bound it since. *)
type native_call_writer =
  | Writer_exited
  | Writer_unproven

type operation_stop =
  | Stopped_operations of { interrupted : bool; cancelled : int }
  | Stop_unconfirmed of string

type pending_stop =
  | Decided of operation_stop
  | After_child of
      { settled : (operation_stop, Keeper_owner_error.error) result Eio.Promise.t
      ; owner_closed : unit Eio.Promise.t
      }

type child_completion =
  | Operation_child_finished of
      { execution : Keeper_operation_runner.operation_execution
      ; ended : Keeper_operation_runner.child_end
      }
  | Autonomous_child_finished :
      { outcome : ('a, exn * Printexc.raw_backtrace) result
      ; resolve : ('a Keeper_turn_slot.autonomous_response, Keeper_owner_error.error) result Eio.Promise.u
      }
      -> child_completion

type current_input_checkpoint =
  { trace_id : Keeper_id.Trace_id.t
  ; session_root : string
  ; observation : Keeper_chat_operation_store.input_checkpoint_observation }

type history_clear_writer =
  { clear_child : Keeper_interrupt_token.t
  ; clear_authority : Keeper_history_clear.authority }

type input_response_writer =
  { response_child:Keeper_interrupt_token.t; response_operation:Operation_id.t;
    response_digest:string; response_authority:Keeper_input_wait_response.authority }

type input_checkpoint_writer =
  { input_trace : Keeper_id.Trace_id.t
  ; input_child : Keeper_interrupt_token.t
  ; input_lane : Keeper_turn_slot.turn_lane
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

(* A ['a command] answers [('a, Keeper_owner_error.error) result]. *)
type _ command =
  | Exact_projection : Keeper_owner_reducer.projection command
  | Read_operations :
      { label : string
      ; read :
          Keeper_chat_operation_store.t ->
          ('a, Keeper_chat_operation_store.error) result
      }
      -> 'a command
      (* One read of the operation store. Nothing else in the Owner depends on
         what was read. *)
  | Write_operations :
      { label : string
      ; write :
          Keeper_chat_operation_store.t ->
          now:float ->
          ('a, Keeper_chat_operation_store.error) result
      }
      -> 'a command
      (* One write to the operation store that needs no check of the Owner's
         state before it and starts nothing after it. A stopping Owner still
         takes it: the child it cancelled records what it already did. *)
  | Apply_meta :
      Keeper_owner_reducer.meta_command * Keeper_input_birth.seed option
      -> (Keeper_meta_contract.keeper_meta option) command
  | Enter_direct_preparation : {operation_id:Operation_id.t;execution_digest:string;child:Keeper_interrupt_token.t} ->
      unit command
  | Wait_direct_preparation :
      { operation_id:Operation_id.t; execution_digest:string;
        observed:Keeper_semantic_execution.gate_checkpoint;
        failure:Agent_core.Error.t; child:Keeper_interrupt_token.t } ->
      Chat_operation.t command
  | Retry_direct_preparation :
      { operation_id:Operation_id.t; expected_revision:int64; execution_digest:string } ->
      Chat_operation.t command
  | Begin_direct_input_response : {operation_id:Operation_id.t;
      observed:Keeper_semantic_execution.input_wait; child:Keeper_interrupt_token.t} ->
      input_response_writer command
  | Prepare_direct_input_response : input_response_writer * Keeper_input_wait_response.plan ->
      unit command
  | Commit_direct_input_response : input_response_writer * Keeper_input_wait_response.receipt ->
      unit command
  | Defer_direct_input_wait : {operation_id:Operation_id.t; child:Keeper_interrupt_token.t;
      request:Agent_core.Agent_input_request.t} ->
      Chat_operation.t command
  | Native_call_writer : string -> native_call_writer command
  | Current_input_checkpoint : current_input_checkpoint command
  | Begin_history_clear : Keeper_interrupt_token.t -> history_clear_writer command
  | Commit_history_clear : history_clear_writer * Keeper_history_clear.receipt -> unit command
  | Begin_input_checkpoint : Keeper_id.Trace_id.t * Keeper_interrupt_token.t -> input_checkpoint_writer command
  | Advance_input_checkpoint : input_checkpoint_writer * input_checkpoint_change ->
      input_checkpoint_writer command
  | Bind_retired_input_cut : input_checkpoint_writer * retired_input_cut ->
      input_checkpoint_writer command
  | Update_direct_native_call :
      {operation_id:Operation_id.t; execution_digest:string; change:Keeper_native_call.change} -> unit command
  | Record_answer_send :
      { operation_id : Operation_id.t; change : Keeper_answer_send.change } -> unit command
  | Receipt_arrived :
      { request_id : string; resolution : Keeper_semantic_execution.receipt_resolution } ->
      Keeper_chat_receipts.receipt_resolution_outcome command
  | Settle_lost_receipt :
      { request_id : string; retain : unit -> (unit, string) result } ->
      Keeper_chat_receipts.receipt_resolution_outcome command
  | Defer_direct_runtime_retry :
      { operation_id : Operation_id.t; execution_digest : string;
        continuation : Keeper_semantic_execution.runtime_retry; retry_wait : runtime_retry_wait option } ->
      Chat_operation.t command
  | Defer_direct_input_restart :
      { operation_id : Operation_id.t; execution_digest : string;
        restart : Keeper_semantic_execution.input_restart } ->
      Chat_operation.t command
  | Resolve_direct_gate : {operation_id:Operation_id.t; resolution:Keeper_semantic_execution.gate_resolution} ->
      Chat_operation.t command
  | Pause_and_interrupt : {target : Keeper_turn_slot.interrupt_target; expected_control_token : string option} -> (Keeper_turn_slot.pause_result * string) command
  | Run_next_operation : { operation_id : Operation_id.t; observed : Keeper_turn_slot.interrupt_target option;
      priority_predecessors : Operation_id.t list option } ->
      Keeper_turn_slot.run_next_result command
  | Submit_operation :
      { operation_id : Operation_id.t
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      }
      -> Keeper_operation_inventory.operation_acceptance command
  | Submit_connector_operation :
      { operation_id : Operation_id.t; source : Yojson.Safe.t; input : Yojson.Safe.t
      ; offer : Keeper_fork_admission.offer option }
      -> Keeper_operation_inventory.connector_acceptance command
  | Submit_interactive_operation :
      { operation_id : Operation_id.t; source : Yojson.Safe.t; input : Yojson.Safe.t
      ; intent : Keeper_turn_slot.interactive_intent }
      -> (Keeper_operation_inventory.operation_acceptance * Keeper_turn_slot.interactive_receipt) command
  | Edit_queued_operation :
      { operation_id : Operation_id.t
      ; input : Yojson.Safe.t
      }
      -> Chat_operation.t command
  | Move_queued_operation_to_end :
      Operation_id.t -> Chat_operation.t command
  | Cancel_queued_operation :
      Operation_id.t -> Chat_operation.t command
  | Stop_matching_operations :
      { matches : Yojson.Safe.t -> bool; authorize : unit -> (bool, string) result }
      -> pending_stop command
  | Claim_next_operation : Keeper_interrupt_token.t option -> (Chat_operation.t option) command
  | Observe_runtime_retry_waits : unit command
  | Complete_restart_settlement :
      prior_writers * (Keeper_chat_operation_settlement.restart_native_call ->
        (Agent_core.Agent.execution_terminal_disposition option, string) result) ->
      (Chat_operation.t list) command
  | Wake_operation_drain : unit command
  | Offer_autonomous_turn :
      { offer : int
      ; run : unit -> 'a
      }
      -> ('a Keeper_turn_slot.autonomous_response) command
  | Withdraw_autonomous_turn : int -> unit command
  | Run_maintenance_if_idle :
      { defer_to_chat : bool
      ; run : unit -> 'a
      }
      -> ('a Keeper_turn_slot.autonomous_response) command
  | Begin_shutdown :
      { operation_id : Keeper_shutdown_types.Operation_id.t }
      -> Keeper_turn_slot.begin_shutdown_result command
  | Rollback_shutdown :
      { operation_id : Keeper_shutdown_types.Operation_id.t }
      -> Keeper_turn_slot.rollback_shutdown_result command
  | Restore_shutdown :
      { operation_id : Keeper_shutdown_types.Operation_id.t }
      -> Keeper_turn_slot.restore_shutdown_result command
  | Transition_shutdown :
      { from_operation_id : Keeper_shutdown_types.Operation_id.t
      ; to_operation_id : Keeper_shutdown_types.Operation_id.t option
      }
      -> Keeper_turn_slot.transition_shutdown_result command
  | Await_idle_after_shutdown : unit command
  | Child_finished : child_completion -> unit command
  | Begin_stopping : unit command

type packed_command =
  | Command :
      'answer command * ('answer, Keeper_owner_error.error) result Eio.Promise.u
      -> packed_command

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

let answer : type a. a command -> answer = function
  | Exact_projection | Read_operations _ | Write_operations _ -> In_its_drain_step
  | Apply_meta _
  | Enter_direct_preparation _
  | Wait_direct_preparation _
  | Retry_direct_preparation _
  | Begin_direct_input_response _
  | Prepare_direct_input_response _
  | Commit_direct_input_response _
  | Defer_direct_input_wait _
  | Native_call_writer _
  | Current_input_checkpoint
  | Begin_history_clear _
  | Commit_history_clear _
  | Begin_input_checkpoint _
  | Advance_input_checkpoint _
  | Bind_retired_input_cut _
  | Update_direct_native_call _
  | Record_answer_send _
  | Receipt_arrived _
  | Settle_lost_receipt _
  | Defer_direct_runtime_retry _
  | Defer_direct_input_restart _
  | Resolve_direct_gate _
  | Pause_and_interrupt _
  | Run_next_operation _
  | Submit_operation _
  | Submit_connector_operation _
  | Submit_interactive_operation _
  | Edit_queued_operation _
  | Move_queued_operation_to_end _
  | Stop_matching_operations _
  | Claim_next_operation _
  | Observe_runtime_retry_waits
  | Complete_restart_settlement _
  | Wake_operation_drain
  | Withdraw_autonomous_turn _
  | Begin_shutdown _
  | Rollback_shutdown _
  | Restore_shutdown _
  | Transition_shutdown _
  | Child_finished _
    -> In_its_drain_step
  | Cancel_queued_operation _
  | Offer_autonomous_turn _
  | Run_maintenance_if_idle _
  | Await_idle_after_shutdown
  | Begin_stopping
    -> Possibly_when_the_child_finishes
;;
