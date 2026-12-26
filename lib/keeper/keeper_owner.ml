module Chat_operation = Keeper_chat_operation
module Command = Keeper_owner_command
module Handle = Keeper_owner_handle

type t = Handle.t

let mailbox_capacity = Handle.mailbox_capacity

type runtime_retry_revalidation = Command.runtime_retry_revalidation =
  | Keep_retry_wait
  | Update_retry_wait of
      { replacement : Keeper_semantic_execution.runtime_retry
      ; next_wait : runtime_retry_wait
      }
and runtime_retry_wait = now:float -> observed:Keeper_semantic_execution.runtime_retry ->
  (runtime_retry_revalidation, string) result

type prior_writers = Command.prior_writers =
  | Prior_writers_exited
  | Prior_writers_unproven

type native_call_writer = Command.native_call_writer =
  | Writer_exited
  | Writer_unproven

type current_input_checkpoint = Command.current_input_checkpoint =
  { trace_id : Keeper_id.Trace_id.t
  ; session_root : string
  ; observation : Keeper_chat_operation_store.input_checkpoint_observation }

type history_clear_writer = Command.history_clear_writer
type input_checkpoint_writer = Command.input_checkpoint_writer

type operation_stop = Command.operation_stop =
  | Stopped_operations of { interrupted : bool; cancelled : int }
  | Stop_unconfirmed of string

type pending_stop = Command.pending_stop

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

let input_response_error_to_string = function
  | Response_owner_error error -> Keeper_owner_error.error_to_string error
  | Response_installation_error error -> Keeper_input_wait_response.installation_error_to_string error
  | Response_intent_error {cause;_} ->
    "input response intent was not confirmed; canonical installation did not begin in this attempt: "
    ^ Keeper_owner_error.error_to_string cause
  | Response_commit_unconfirmed {cause;_} ->
    "input response files were installed but journal acknowledgement is unconfirmed; reconcile before retry: "
    ^ Keeper_owner_error.error_to_string cause
;;

let projection = Handle.projection
let meta_write_unsettled = Handle.meta_write_unsettled
let chat_control_token = Handle.chat_control_token
let operation_projection = Handle.operation_projection
let turn_in_flight = Handle.turn_in_flight
let busy = Handle.busy
let shutdown_operation_id = Handle.shutdown_operation_id

let close_operation_store ~keeper_name (actor : Keeper_owner_actor.t) =
  match Keeper_chat_operation_store.close actor.operation_store with
  | Ok () -> ()
  | Error error ->
    Log.Keeper.error
      "keeper_owner: operation store close failed keeper=%s error=%s"
      keeper_name
      (Keeper_chat_operation_store.error_to_string error)
;;

(* The observer runs in the daemon that contains the fault, so what it raises
   is contained too. Only the cancellation of this very fiber passes. *)
let report_bulkhead_fault t ~on_bulkhead_fault exn =
  let keeper_name = t.Handle.keeper_name in
  Option.iter
    (fun observe ->
       try observe t exn with
       | Eio.Cancel.Cancelled _ as cancelled ->
         (match Eio.Fiber.check () with
          | () ->
            Log.Keeper.error ~keeper_name
              "keeper_owner bulkhead fault observer cancelled locally: %s"
              (Printexc.to_string cancelled)
          | exception (Eio.Cancel.Cancelled _) -> raise cancelled)
       | observer_exn ->
         Log.Keeper.error ~keeper_name
           "keeper_owner bulkhead fault observer failed: %s"
           (Printexc.to_string observer_exn))
    on_bulkhead_fault
;;

(* Per-Keeper [Eio.Switch] bulkhead (#53995): every turn fiber, retry timer,
   and drain loop for this Keeper runs strictly inside [keeper_sw], NEVER on
   the parent server switch [sw] ([pool.sw]). An unexpected fault inside this
   Keeper tears down only [keeper_sw], closes only this Keeper's operation
   store, marks only this Keeper closed, and notifies [on_bulkhead_fault],
   leaving the MASC server and all sibling Keepers unaffected. Only parent
   cancellation (server shutdown) propagates out of the supervisor daemon. *)
let run_bulkhead t ~on_bulkhead_fault run =
  let keeper_name = t.Handle.keeper_name in
  try Eio.Switch.run run with
  | Eio.Cancel.Cancelled _ as exn ->
    Handle.stop_answering t;
    (* Re-raise parent/server shutdown cancellation; contain only
       keeper-local cancellations so sibling Keepers stay alive. *)
    (match Eio.Fiber.check () with
     | () ->
       Log.Keeper.error ~keeper_name
         "keeper_owner bulkhead contained local cancellation: %s"
         (Printexc.to_string exn);
       report_bulkhead_fault t ~on_bulkhead_fault exn
     | exception (Eio.Cancel.Cancelled _) -> raise exn)
  | exn ->
    Handle.stop_answering t;
    Log.Keeper.error ~keeper_name
      "keeper_owner bulkhead isolated fault (server and sibling keepers unaffected): %s"
      (Printexc.to_string exn);
    report_bulkhead_fault t ~on_bulkhead_fault exn
;;

let start_with
      ~on_bulkhead_fault
      ~stored_answer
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
  let open Result.Syntax in
  let admission_root = Keeper_registry_types.Registry_base_path.of_input_exn base_path in
  let* state =
    Keeper_owner_reducer.create ~keeper_name initial_meta
    |> Result.map_error (fun error -> Keeper_owner_error.Reducer_rejected error)
  in
  let projection = Keeper_owner_reducer.projection state in
  let* opened =
    Keeper_owner_restart.open_store ~path:operation_store_path ~keeper_name ~base_path
      ~meta:projection.meta ~operation_runner ~stored_answer ~now
  in
  let t =
    Handle.create ~keeper_name ~base_path ~admission_root ~projection
      ~operation_projection:opened.Keeper_owner_restart.inventory ~failed_at_start:opened.failed
  in
  (* The tool call that starts a Keeper ends long before its Owner does. *)
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Otel_spans.without_span @@ fun () ->
    run_bulkhead t ~on_bulkhead_fault (fun keeper_sw ->
      let actor =
        Keeper_owner_actor.create ~owner:t ~keeper_sw ~meta_store:store ~session_root ~now
          ~operation_runner ~stored_answer ~state ~operation_store:opened.store
          ~pending_restart_calls:opened.pending_calls ~inherited_calls:opened.inherited_calls
      in
      Eio.Switch.on_release keeper_sw (fun () ->
        Handle.stop_answering t;
        Atomic.set t.projection { (Handle.projection t) with stopping = true };
        close_operation_store ~keeper_name actor);
      Keeper_owner_loop.run actor);
    `Stop_daemon);
  Ok t
;;

let start = start_with ~on_bulkhead_fault:None ~stored_answer:(fun _ -> None)

let start_supervised ~on_bulkhead_fault =
  start_with ~on_bulkhead_fault:(Some on_bulkhead_fault)
;;

(* Runs [f] with the token of the child this fiber belongs to. *)
let as_child ~otherwise f =
  match Keeper_turn_preview_owner.current () with
  | Some child -> f child
  | None -> Keeper_owner_actor.refuse otherwise
;;

(* As {!as_child}, for the child that captured a writer. *)
let as_writer child ~otherwise f =
  match Keeper_turn_preview_owner.current () with
  | Some caller when Keeper_interrupt_token.equal caller child -> f ()
  | Some _ | None -> Keeper_owner_actor.refuse otherwise
;;

let read t ~label read = Handle.request t (Command.Read_operations { label; read })
let write t ~label write = Handle.request t (Command.Write_operations { label; write })

let read_operations = read

(* {1 Metadata} *)

let exact_projection t = Handle.request t Command.Exact_projection
let apply_meta t command = Handle.request t (Command.Apply_meta (command, None))
let create_from_input_birth t meta seed =
  Handle.request t (Command.Apply_meta (Keeper_owner_reducer.Create meta, Some seed))
;;

(* {1 Preparation of an official dispatch} *)

let enter_direct_preparation t ~operation_id ~execution_digest =
  as_child ~otherwise:"official dispatch admission requires an inherited executing child" (fun child ->
    Handle.request t (Command.Enter_direct_preparation { operation_id; execution_digest; child }))
;;

let direct_preparation_wait t ~operation_id =
  read t ~label:"read direct preparation wait" (fun store ->
    Keeper_chat_preparation_wait.direct_preparation_wait store ~operation_id)
;;

let wait_direct_preparation t ~operation_id ~execution_digest ~observed ~failure =
  as_child ~otherwise:"preparation waiting requires an inherited executing child" (fun child ->
    Handle.request t
      (Command.Wait_direct_preparation { operation_id; execution_digest; observed; failure; child }))
;;

let retry_direct_preparation t ~operation_id ~expected_revision ~execution_digest =
  Handle.request t
    (Command.Retry_direct_preparation { operation_id; expected_revision; execution_digest })
;;

(* {1 Cooperative checkpoints and receipts} *)

let direct_checkpoint t ~operation_id =
  read t ~label:"read direct cooperative checkpoint" (fun store ->
    Keeper_chat_checkpoint_wait.direct_checkpoint store ~operation_id)
;;

let defer_direct_checkpoint ?(receipt_waits = []) t ~operation_id ~execution_digest ~checkpoint =
  write t ~label:"defer direct cooperative checkpoint" (fun store ~now ->
    Keeper_chat_checkpoint_wait.defer_direct_checkpoint ~receipt_waits store ~now
      ~operation_id ~execution_digest ~checkpoint)
;;

let resume_direct_checkpoint t ~operation_id ~observed =
  write t ~label:"resume direct cooperative checkpoint" (fun store ~now ->
    Keeper_chat_checkpoint_wait.resume_direct_checkpoint store ~now ~operation_id ~observed)
;;

let receipt_arrived t ~request_id ~resolution =
  Handle.request t (Command.Receipt_arrived { request_id; resolution })
;;

let settle_lost_receipt t ~request_id ~retain =
  Handle.request t (Command.Settle_lost_receipt { request_id; retain })
;;

(* {1 Native calls and input checkpoints} *)

let direct_native_call t ~operation_id =
  read t ~label:"read direct native execution" (fun store ->
    Keeper_chat_native_call.direct_native_call store ~operation_id)
;;

let native_call_writer t ~call_id = Handle.request t (Command.Native_call_writer call_id)

let update_direct_native_call t ~operation_id ~execution_digest change =
  Handle.request t (Command.Update_direct_native_call { operation_id; execution_digest; change })
;;

let bind_direct_native_call t ~operation_id ~execution_digest ~observed ~call =
  update_direct_native_call t ~operation_id ~execution_digest
    (Keeper_native_call.Bind { observed; call })
;;

let checkpoint_direct_native_call t ~operation_id ~execution_digest ~call_id ~observed ~checkpoint =
  update_direct_native_call t ~operation_id ~execution_digest
    (Keeper_native_call.Checkpoint { call_id; observed; checkpoint })
;;

let terminal_direct_native_call t ~operation_id ~execution_digest ~call_id ~disposition =
  update_direct_native_call t ~operation_id ~execution_digest
    (Keeper_native_call.Terminal { call_id; disposition })
;;

let go_on_from_direct_native_call t ~operation_id ~execution_digest ~call_id =
  update_direct_native_call t ~operation_id ~execution_digest
    (Keeper_native_call.Go_on { call_id })
;;

let begin_answer_send t ~operation_id ~turn_ref =
  Handle.request t
    (Command.Record_answer_send { operation_id; change = Keeper_answer_send.Begin { turn_ref } })
;;

let confirm_answer_send t ~operation_id =
  Handle.request t
    (Command.Record_answer_send { operation_id; change = Keeper_answer_send.Confirm })
;;

let current_input_checkpoint t = Handle.request t Command.Current_input_checkpoint

let input_checkpoint t ~trace_id =
  read t ~label:"read input checkpoint owner" (fun store ->
    Keeper_chat_input_checkpoint.input_checkpoint store ~trace_id)
;;

let begin_input_checkpoint t ~trace_id =
  as_child ~otherwise:"input writer capture requires an inherited executing child" (fun child ->
    Handle.request t (Command.Begin_input_checkpoint (trace_id, child)))
;;

let input_checkpoint_reference (writer : input_checkpoint_writer) = writer.input_reference

let advance_input_checkpoint t (writer : input_checkpoint_writer) change =
  as_writer writer.input_child
    ~otherwise:"input publication caller does not own the captured child"
    (fun () -> Handle.request t (Command.Advance_input_checkpoint (writer, change)))
;;

let advance_autonomous_input_checkpoint ?(allow_turn_reset = false) t ~writer ~checkpoint =
  advance_input_checkpoint t writer (Command.Autonomous_input { checkpoint; allow_turn_reset })
;;

let advance_direct_input_checkpoint ?(allow_turn_reset = false) t ~writer ~operation_id ~execution_digest ~call_id ~observed ~checkpoint =
  advance_input_checkpoint t writer
    (Command.Direct_input
       { operation_id; execution_digest; call_id; observed; checkpoint; allow_turn_reset })
;;

let bind_retired_input_cut t ~(writer : input_checkpoint_writer) ~operation_id ~execution_digest ~observed ~call ~cut =
  as_writer writer.input_child
    ~otherwise:"input history cut requires its inherited Owner child"
    (fun () ->
       Handle.request t
         (Command.Bind_retired_input_cut
            (writer, { operation_id; execution_digest; observed; call; cut })))
;;

(* {1 Clearing the history} *)

let begin_history_clear t =
  as_child ~otherwise:"history clear admission requires an inherited maintenance child" (fun child ->
    Handle.request t (Command.Begin_history_clear child))
;;

let history_clear_authority (writer : history_clear_writer) = writer.clear_authority

let commit_history_clear t ~(writer : history_clear_writer) ~receipt =
  as_writer writer.clear_child
    ~otherwise:"history clear publication requires its inherited maintenance child"
    (fun () -> Handle.request t (Command.Commit_history_clear (writer, receipt)))
;;

(* {1 Runtime retries and input restarts} *)

let direct_runtime_retry t ~operation_id =
  read t ~label:"read direct runtime continuation" (fun store ->
    Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id)
;;

let defer_direct_runtime_retry ?retry_wait t ~operation_id ~execution_digest ~continuation =
  Handle.request t
    (Command.Defer_direct_runtime_retry { operation_id; execution_digest; continuation; retry_wait })
;;

let resume_direct_runtime_retry t ~operation_id ~observed =
  write t ~label:"resume direct runtime continuation" (fun store ~now ->
    Keeper_chat_retry_wait.resume_direct_runtime_retry store ~now ~operation_id ~observed)
;;

let direct_input_restart t ~operation_id =
  read t ~label:"read original direct input restart" (fun store ->
    Keeper_chat_retry_wait.direct_input_restart store ~operation_id)
;;

let defer_direct_input_restart t ~operation_id ~execution_digest ~restart =
  Handle.request t (Command.Defer_direct_input_restart { operation_id; execution_digest; restart })
;;

let begin_direct_input_restart t ~operation_id =
  write t ~label:"begin direct input restart" (fun store ~now ->
    Keeper_chat_retry_wait.begin_direct_input_restart store ~now ~operation_id)
;;

let wake_operation_drain t = Handle.request t Command.Wake_operation_drain

(* {1 Gate waits} *)

let direct_gate_state t ~operation_id =
  read t ~label:"read direct Gate wait" (fun store ->
    Keeper_chat_gate_wait.direct_gate_state store ~operation_id)
;;

let direct_gate_waits t =
  read t ~label:"read waiting direct Gate operations" Keeper_chat_gate_wait.direct_gate_waits
;;

let direct_gate_obligations t ~operation_id =
  read t ~label:"read direct Gate obligations" (fun store ->
    Keeper_chat_gate_wait.direct_gate_obligations store ~operation_id)
;;

let direct_gate_told t ~operation_id =
  read t ~label:"read told direct Gate approval" (fun store ->
    Keeper_chat_gate_wait.direct_gate_told store ~operation_id)
;;

let direct_gate_binding t ~operation_id =
  read t ~label:"read unresolved Gate binding" (fun store ->
    Keeper_chat_gate_wait.direct_gate_binding store ~operation_id)
;;

let direct_gate_bindings t =
  read t ~label:"read unresolved direct Gate sources" Keeper_chat_gate_wait.direct_gate_bindings
;;

let defer_direct_gate t ~operation_id ~execution_digest ~waiting =
  write t ~label:"suspend direct Gate operation" (fun store ~now ->
    Keeper_chat_gate_wait.defer_direct_gate store ~now ~operation_id ~execution_digest ~waiting)
;;

let defer_direct_gate_reconciliation t ~operation_id ~execution_digest ~binding ~diagnostic =
  write t ~label:"retain direct Gate reconciliation" (fun store ~now ->
    Keeper_chat_gate_wait.defer_direct_gate_reconciliation store ~now
      ~operation_id ~execution_digest ~binding ~diagnostic)
;;

let reconcile_direct_gate_binding t ~operation_id ~binding ~waiting =
  write t ~label:"confirm original direct Gate source" (fun store ~now ->
    Keeper_chat_gate_wait.reconcile_direct_gate_binding store ~now ~operation_id ~binding ~waiting)
;;

let discharge_direct_gate t ~operation_id ~obligation =
  write t ~label:"record admitted Gate evidence" (fun store ~now ->
    Keeper_chat_gate_wait.discharge_direct_gate store ~now ~operation_id ~obligation)
;;

let resolve_direct_gate t ~operation_id ~resolution =
  Handle.request t (Command.Resolve_direct_gate { operation_id; resolution })
;;

let resume_direct_gate t ~operation_id ~waiting ~resolution =
  write t ~label:"resume direct Gate operation" (fun store ~now ->
    Keeper_chat_gate_wait.resume_direct_gate store ~now ~operation_id ~waiting ~resolution)
;;

(* {1 Chat operations} *)

let exact_operation t operation_id =
  read t ~label:"lookup Keeper chat operation" (fun store ->
    Keeper_chat_operation_store.get store operation_id)
;;

let operations_beginning_with t ~prefix ~counted =
  read t ~label:"find Keeper chat operations by id beginning" (fun store ->
    Keeper_chat_operation_store.operations_beginning_with store ~prefix ~counted)
;;

let batch_operations t operation_id =
  read t ~label:"read shared chat execution" (fun store ->
    Keeper_chat_operation_store.batch_operations store ~operation_id)
;;

let undelivered_replies t =
  read t ~label:"read the undelivered chat replies" Keeper_chat_operation_store.undelivered_replies
;;

let failed_operations_at_start t = t.Handle.failed_at_start

let complete_restart_settlement t ~prior_writers ~journal_terminal =
  Handle.request t (Command.Complete_restart_settlement (prior_writers, journal_terminal))
;;

let pause_and_interrupt ?expected_control_token t target =
  Handle.request t (Command.Pause_and_interrupt { target; expected_control_token })
;;

let interrupt_turn = pause_and_interrupt

let run_next_operation ?priority_predecessors t ~operation_id ~observed =
  Handle.request t (Command.Run_next_operation { operation_id; observed; priority_predecessors })
;;

let submit_interactive_operation t ~operation_id ~source ~input ~intent =
  Handle.request t (Command.Submit_interactive_operation { operation_id; source; input; intent })
;;

let submit_connector_operation t ~operation_id ~source ~input ~offer =
  Handle.request t (Command.Submit_connector_operation { operation_id; source; input; offer })
;;

let submit_operation t ~operation_id ~source ~input =
  Handle.request t (Command.Submit_operation { operation_id; source; input })
;;

let list_queued_operations t ~after_sequence ~limit =
  read t ~label:"list queued Keeper chat operations" (fun store ->
    Keeper_chat_operation_queue.list_queued store ~after_sequence ~limit)
;;

let edit_queued_operation t ~operation_id ~input =
  Handle.request t (Command.Edit_queued_operation { operation_id; input })
;;

let move_queued_operation_to_end t operation_id =
  Handle.request t (Command.Move_queued_operation_to_end operation_id)
;;

let cancel_queued_operation t operation_id =
  Handle.request t (Command.Cancel_queued_operation operation_id)
;;

let begin_operation_stop t ~matches ~authorize =
  Handle.request t (Command.Stop_matching_operations { matches; authorize })
;;

let await_operation_stop = function
  | Command.Decided stop -> Ok stop
  | Command.After_child { settled; owner_closed } ->
    Handle.await_response ~closed:owner_closed settled
;;

let claim_next_operation t = Handle.request t (Command.Claim_next_operation None)

let succeed_running_operation t ~operation_id ~outcome_ref =
  write t ~label:"succeed running Keeper chat operation" (fun store ~now ->
    Keeper_chat_operation_settlement.succeed_running store ~now ~operation_id ~outcome_ref)
;;

(* {1 Turns of the other lines} *)

let run_autonomous_turn t run =
  let offer = Atomic.fetch_and_add t.Handle.autonomous_offers 1 in
  match Handle.request t (Command.Offer_autonomous_turn { offer; run }) with
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (* The offer may still be parked. Withdraw it so the Owner does not start
       a turn nobody waits for; the handover itself is protected. *)
    let backtrace = Printexc.get_raw_backtrace () in
    Handle.notify t (Command.Withdraw_autonomous_turn offer);
    Printexc.raise_with_backtrace exn backtrace
  | Error _ as error -> error
  | Ok (Keeper_turn_slot.Autonomous_ran value) -> Ok (`Ran value)
  | Ok (Keeper_turn_slot.Autonomous_busy block) -> Ok (`Busy block)
  | Ok (Keeper_turn_slot.Autonomous_raised (Keeper_owner_signals.Stop_active_child, _)) -> Error Keeper_owner_error.Owner_stopping
  | Ok (Keeper_turn_slot.Autonomous_raised (exn, _))
    when Keeper_registry_types.is_operator_interrupt exn ->
    (* [interrupt] fails the child switch, so [Switch.run] raises this even
       after the turn body caught it and returned. The chat child turns the
       same exception into a Turn_cancelled settlement; here it used to
       escape into the keepalive fiber, and the registry recorded a crash
       and restarted the Keeper for an operator's message. *)
    Ok `Interrupted
  (* A [Cancelled] arriving here came from the server root switch, which is
     also this fiber's ancestor: [pool.sw] is the switch
     [bin/masc_server_process.ml] fails on shutdown, and the HTTP listener and
     its per-connection switches hang off the same root. [Cancel.cancel] walks that tree in one recursion
     (eio [cancel.ml:134-146]), so by the time the child's outcome gets here
     this fiber is cancelled too and re-raising is the consistent answer --
     [Eio.Fiber.check ()] would raise the same way.

     That holds only while every caller shares the root. [cancel_child] skips
     a protected context ([cancel.ml:145]), so wrapping a call to this
     function in [Eio.Cancel.protect] would leave the caller running while
     the owner is cancelled, and this line would then raise a cancellation
     the caller's own context never produced. Nothing in the types prevents
     that; this comment is the only thing that does. *)
  | Ok (Keeper_turn_slot.Autonomous_raised (exn, backtrace)) ->
    Printexc.raise_with_backtrace exn backtrace
;;

(* Maintenance is not interruptible ([Interrupt_maintenance_running]), so an
   operator interrupt reaching this lane is not a translated outcome. *)
let run_maintenance_if_idle ?(defer_to_chat = false) t run =
  match Handle.request t (Command.Run_maintenance_if_idle { defer_to_chat; run }) with
  | Error _ as error -> error
  | Ok (Keeper_turn_slot.Autonomous_ran value) -> Ok (`Ran value)
  | Ok (Keeper_turn_slot.Autonomous_busy block) -> Ok (`Busy block)
  | Ok (Keeper_turn_slot.Autonomous_raised (Keeper_owner_signals.Stop_active_child, _)) -> Error Keeper_owner_error.Owner_stopping
  (* Same reasoning as the autonomous lane above, and the same way to break
     it: the four callers of this function all sit under the server root
     switch, so a cancellation that reached the owner reached them too. A
     caller wrapped in [Eio.Cancel.protect] would not be, and this line would
     hand it a cancellation its own context never produced. *)
  | Ok (Keeper_turn_slot.Autonomous_raised (exn, backtrace)) ->
    Printexc.raise_with_backtrace exn backtrace
;;

(* {1 Input waits} *)

let direct_input_wait t ~operation_id =
  read t ~label:"read original direct input wait" (fun store ->
    Keeper_chat_input_wait.direct_input_wait store ~operation_id)
;;

let defer_direct_input_wait t ~operation_id ~request =
  as_child ~otherwise:"input waiting requires an inherited executing child" (fun child ->
    Handle.request t (Command.Defer_direct_input_wait { operation_id; child; request }))
;;

let respond_direct_input_wait t ~net ~operation_id ~observed ~response =
  let invalid detail = Error (Response_owner_error (Keeper_owner_error.Operation_rejected (Keeper_chat_operation_store.Invalid_input detail))) in
  let run () =
    let open Result.Syntax in
    let* child = match Keeper_turn_preview_owner.current () with
      | Some child -> Ok child | None -> invalid "response has no inherited maintenance child" in
    let* writer = Handle.request t (Command.Begin_direct_input_response {operation_id;observed;child})
      |> Result.map_error (fun error -> Response_owner_error error) in
    let* plan = Keeper_input_wait_response.prepare_installation ~net ~authority:writer.Command.response_authority ~response
      |> Result.map_error (fun error -> Response_installation_error error) in
    let* () = Handle.request t (Command.Prepare_direct_input_response (writer,plan))
      |> Result.map_error (fun cause -> Response_intent_error
        {prepared_intent=Keeper_input_wait_response.planned_intent plan;cause}) in
    let* receipt = Keeper_input_wait_response.install plan
      |> Result.map_error (fun error -> Response_installation_error error) in
    Handle.request t (Command.Commit_direct_input_response (writer,receipt))
      |> Result.map_error (fun cause -> Response_commit_unconfirmed
        {installed_checkpoint=Keeper_input_wait_response.installed_checkpoint receipt;cause}) in
  match run_maintenance_if_idle t run with
  | Error error -> Error (Response_owner_error error)
  | Ok (`Busy block) -> Ok (`Busy block)
  | Ok (`Ran (Error _ as error)) -> error
  | Ok (`Ran (Ok ())) -> Ok `Accepted
;;

(* {1 Shutdown} *)

let begin_shutdown t ~operation_id = Handle.request t (Command.Begin_shutdown { operation_id })
let rollback_shutdown t ~operation_id = Handle.request t (Command.Rollback_shutdown { operation_id })
let restore_shutdown t ~operation_id = Handle.request t (Command.Restore_shutdown { operation_id })

let transition_shutdown t ~from_operation_id ~to_operation_id =
  Handle.request t (Command.Transition_shutdown { from_operation_id; to_operation_id })
;;

let await_idle_after_shutdown t = Handle.request t Command.Await_idle_after_shutdown
let begin_stopping t = Handle.request t Command.Begin_stopping

module For_testing = struct
  let mailbox_depth t = Eio.Stream.length t.Handle.mailbox
  let enqueue_unless_closed = Handle.enqueue_unless_closed
  let commit_metadata_transition ~base_path ~keeper_name store transition =
    Keeper_meta_commit.commit
      ~on_uncertain:
        (Keeper_meta_commit.observe_uncertain_write ~unsettled:(Atomic.make false) ~base_path ~keeper_name
           ~moves_roster:(Keeper_meta_commit.creates_or_removes_meta transition.Keeper_owner_reducer.persistence))
      store
      transition
end
