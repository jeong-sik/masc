module Actor = Keeper_owner_actor
module Checkpoints = Keeper_owner_checkpoints
module Command = Keeper_owner_command
module Input_waits = Keeper_owner_input_waits
module Preparation_waits = Keeper_owner_preparation_waits
module Queue = Keeper_owner_queue
module Receipts = Keeper_owner_receipts
module Retry_waits = Keeper_owner_retry_waits
module Settlement = Keeper_owner_settlement
module Shutdown = Keeper_owner_shutdown
module Slot = Keeper_owner_slot
module Stops = Keeper_owner_stops
module Store = Keeper_owner_store

(* Runs one command and answers it, or keeps [resolve] until the child that
   holds the slot finishes. *)
let step (type answer) (a : Actor.t) (command : answer Command.command)
    (resolve : (answer, Keeper_owner_error.error) result Eio.Promise.u) : Actor.next =
  let answer response = Eio.Promise.resolve resolve response in
  let answered response = answer response; Actor.Take_next in
  let answered_and_started response = answer response; Slot.start_next_turn a; Actor.Take_next in
  let handled () = Actor.Take_next in
  match command with
  | Command.Exact_projection -> answered (Ok (Keeper_owner_reducer.projection a.state))
  | Command.Read_operations { label; read } -> answered (Store.read a ~label read)
  | Command.Write_operations { label; write } ->
    answered (Store.write a ~label (fun store -> write store ~now:(a.now ())))
  | Command.Apply_meta (command, initial_input) ->
    handled (Keeper_owner_metadata.apply a command initial_input ~answer)
  | Command.Complete_restart_settlement (prior_writers, journal_terminal) ->
    Keeper_owner_restart.complete a ~prior_writers ~journal_terminal ~answer
  | Command.Enter_direct_preparation { operation_id; execution_digest; child } ->
    answered (Preparation_waits.enter a ~operation_id ~execution_digest ~child)
  | Command.Wait_direct_preparation { operation_id; execution_digest; observed; failure; child } ->
    answered (Preparation_waits.wait a ~operation_id ~execution_digest ~observed ~failure ~child)
  | Command.Retry_direct_preparation { operation_id; expected_revision; execution_digest } ->
    (match Preparation_waits.retry a ~operation_id ~expected_revision ~execution_digest with
     | Ok _ as response -> answered_and_started response
     | Error _ as response -> answered response)
  | Command.Native_call_writer call_id -> answered (Ok (Checkpoints.native_call_writer a call_id))
  | Command.Update_direct_native_call { operation_id; execution_digest; change } ->
    answered (Checkpoints.update_native_call a ~operation_id ~execution_digest change)
  | Command.Record_answer_send { operation_id; change } ->
    answered (Checkpoints.record_answer_send a ~operation_id change)
  | Command.Current_input_checkpoint -> answered (Checkpoints.current_input a)
  | Command.Begin_history_clear caller -> answered (Checkpoints.begin_history_clear a caller)
  | Command.Commit_history_clear (writer, receipt) ->
    answered (Checkpoints.commit_history_clear a writer receipt)
  | Command.Begin_input_checkpoint (trace_id, caller) ->
    answered (Checkpoints.begin_input a trace_id caller)
  | Command.Advance_input_checkpoint (writer, change) ->
    answered (Checkpoints.advance_input a writer change)
  | Command.Bind_retired_input_cut (writer, cut) ->
    answered (Checkpoints.bind_retired_input_cut a writer cut)
  | Command.Begin_direct_input_response { operation_id; observed; child } ->
    answered (Input_waits.begin_response a ~operation_id ~observed ~child)
  | Command.Prepare_direct_input_response (writer, plan) ->
    answered (Input_waits.prepare_response a writer plan)
  | Command.Commit_direct_input_response (writer, receipt) ->
    answered (Input_waits.commit_response a writer receipt)
  | Command.Defer_direct_input_wait { operation_id; child; request } ->
    answered (Input_waits.defer a ~operation_id ~child ~request)
  | Command.Receipt_arrived { request_id; resolution } ->
    handled (Receipts.arrived a ~request_id ~resolution ~answer)
  | Command.Settle_lost_receipt { request_id; retain } ->
    handled (Receipts.settle_lost a ~request_id ~retain ~answer)
  | Command.Defer_direct_runtime_retry { operation_id; execution_digest; continuation; retry_wait } ->
    answered (Retry_waits.defer a ~operation_id ~execution_digest ~continuation ~retry_wait)
  | Command.Defer_direct_input_restart { operation_id; execution_digest; restart } ->
    answered (Retry_waits.defer_input_restart a ~operation_id ~execution_digest ~restart)
  | Command.Observe_runtime_retry_waits -> handled (Retry_waits.observe a ~answer)
  | Command.Wake_operation_drain -> handled (Retry_waits.wake_drain a ~answer)
  | Command.Resolve_direct_gate { operation_id; resolution } ->
    answered_and_started
      (Store.write a ~label:"resolve direct Gate obligation" (fun store ->
         Keeper_chat_gate_wait.resolve_direct_gate store ~now:(a.now ()) ~operation_id ~resolution))
  | Command.Pause_and_interrupt { target; expected_control_token } ->
    answered (Stops.pause_and_interrupt a ~target ~expected_control_token)
  | Command.Run_next_operation { operation_id; observed; priority_predecessors } ->
    handled (Queue.run_next a ~operation_id ~observed ~priority_predecessors ~answer)
  | Command.Submit_operation { operation_id; source; input } ->
    answered_and_started (Queue.submit a ~operation_id ~source ~input)
  | Command.Submit_connector_operation { operation_id; source; input; offer } ->
    handled (Queue.submit_connector a ~operation_id ~source ~input ~offer ~answer)
  | Command.Submit_interactive_operation { operation_id; source; input; intent } ->
    handled (Queue.submit_interactive a ~operation_id ~source ~input ~intent ~answer)
  | Command.Edit_queued_operation { operation_id; input } ->
    answered (Queue.edit a ~operation_id ~input)
  | Command.Move_queued_operation_to_end operation_id -> answered (Queue.move_to_end a operation_id)
  | Command.Claim_next_operation caller -> answered (Queue.claim_next a caller)
  | Command.Cancel_queued_operation operation_id ->
    handled (Stops.cancel_queued a operation_id ~answer)
  | Command.Stop_matching_operations { matches; authorize } ->
    answered (Actor.unless_leaving a (fun () -> Stops.stop_matching a ~matches ~authorize))
  | Command.Offer_autonomous_turn { offer; run } ->
    handled (Slot.offer_autonomous a ~offer ~run ~resolve)
  | Command.Withdraw_autonomous_turn offer ->
    Slot.withdraw_autonomous a offer;
    answered (Ok ())
  | Command.Run_maintenance_if_idle { defer_to_chat; run } ->
    handled (Slot.run_maintenance_if_idle a ~defer_to_chat ~run ~resolve)
  | Command.Child_finished completion ->
    Settlement.finish_child a completion ~answer;
    Slot.start_next_turn a;
    handled ()
  | Command.Begin_shutdown { operation_id } -> handled (Shutdown.begin_ a operation_id ~answer)
  | Command.Rollback_shutdown { operation_id } -> handled (Shutdown.rollback a operation_id ~answer)
  | Command.Restore_shutdown { operation_id } -> handled (Shutdown.restore a operation_id ~answer)
  | Command.Transition_shutdown { from_operation_id; to_operation_id } ->
    handled (Shutdown.transition a ~from_operation_id ~to_operation_id ~answer)
  | Command.Await_idle_after_shutdown -> handled (Shutdown.await_idle a ~resolve)
  | Command.Begin_stopping -> handled (Shutdown.begin_stopping a ~resolve)
;;

let rec drain (a : Actor.t) =
  (* Every command that can raise the fence returns here, so a fence up
     now has a recovery wake armed before the mailbox waits again; no
     client command is needed to lift it (#36205). *)
  Retry_waits.arm_before_next_command a;
  match Eio.Stream.take a.owner.mailbox with
  | Command.Command (command, resolve) ->
    (match step a command resolve with
     | Actor.Take_next -> drain a
     | Actor.Stop_draining -> ())
;;

let run (a : Actor.t) =
  (* What the restart settlement released. The registry holds its pool lock
     while [Keeper_owner.start] runs, so the removal belongs to this fiber
     rather than to [start], and it never waits for a session lock. *)
  Store.release_committed_checkpoints a;
  Slot.start_next_turn a;
  (* The defer-time wake died with the previous process; re-arm it inside
     this Keeper's bulkhead switch. *)
  Retry_waits.rearm_cooling_wake a;
  (* Cancellation reaches the drain at its [Stream.take]. Whatever the
     reason, the drain is the owner's only reader, so leaving it means no
     queued or future command will be answered. *)
  Fun.protect
    ~finally:(fun () -> Keeper_owner_handle.stop_answering a.owner)
    (fun () -> drain a)
;;
