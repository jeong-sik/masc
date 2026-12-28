module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Settlement = Keeper_chat_operation_settlement
module Actor = Keeper_owner_actor
module Command = Keeper_owner_command
module Store = Keeper_owner_store

type opened =
  { store : Keeper_chat_operation_store.t
  ; inventory : Keeper_operation_inventory.operation_projection
  ; cut_off : Operation_id.t option
  ; failed : Chat_operation.t list
  ; pending_calls : Settlement.restart_native_call list
  ; inherited_calls : Keeper_native_call.t list
  }

(* [interrupted_count] in the inventory is cumulative, so it cannot answer
   "did this restart cut anything off". That is the question asked right
   after a bad swap, and the answer is only available here. *)
let log_cut_off ~keeper_name ~became ~interrupted =
  match became, interrupted with
  | _, _ :: _ ->
    Log.Keeper.routine ~keeper_name "restart interrupted %d running chat operation(s)"
      (List.length interrupted)
  | Some { Chat_operation.operation_id; state = Chat_operation.Queued; _ }, [] ->
    Log.Keeper.info ~keeper_name
      "restart cut the run of chat operation %s off; it is back in the queue"
      (Operation_id.to_string operation_id)
  | ( Some
        { Chat_operation.state =
            ( Chat_operation.Running _ | Chat_operation.Succeeded _ | Chat_operation.Failed _
            | Chat_operation.Cancelled _ )
        ; _
        }
    | None ), [] -> ()
;;

let settle_opened store ~keeper_name ~base_path ~meta ~stored_answer ~now =
  let open Result.Syntax in
  let run = Keeper_operation_inventory.run_operation_store in
  let cause = Settlement.After_process_restart in
  (* Read first: what follows ends this operation or puts it back in the queue. *)
  let* cut_off =
    run ~label:"read the operation that was cut off" (fun () ->
      Keeper_chat_operation_queue.operation_cut_off store)
  in
  let* concluded =
    Keeper_operation_runner.settle_concluded store ~keeper_name ~stored_answer ~cause ~now
  in
  let* unable =
    run ~label:"settle Keeper chat operations after restart" (fun () ->
      Settlement.settle_running_without_executor_with_journal_terminal
        ~observations:[] ~cause store ~now)
  in
  let interrupted = concluded @ unable in
  let* became =
    match cut_off with
    | None -> Ok None
    | Some operation_id ->
      run ~label:"read what became of it" (fun () ->
        Keeper_chat_operation_store.get store operation_id)
  in
  log_cut_off ~keeper_name ~became ~interrupted;
  let* inventory =
    Keeper_operation_inventory.read_operation_projection ~meta ~base_path ~keeper:keeper_name store ~now
  in
  let+ failed, pending_calls, inherited_calls =
    run ~label:"read restart recovery operations" (fun () ->
      let* failed = Keeper_chat_operation_store.list_failed store in
      let* pending_calls = Settlement.running_native_calls store in
      let+ inherited_calls = Settlement.active_native_calls store in
      failed, pending_calls, inherited_calls)
  in
  { store; inventory; cut_off; failed; pending_calls; inherited_calls }, interrupted
;;

let open_store ~path ~keeper_name ~base_path ~meta ~operation_runner ~stored_answer ~now =
  let open Result.Syntax in
  Result.map_error Keeper_owner_error.owner_error_of_operation_error
    (let* store =
       Keeper_operation_inventory.run_operation_store ~label:"open Keeper chat operation store" (fun () ->
         Keeper_chat_operation_store.open_or_create ~path)
     in
     match settle_opened store ~keeper_name ~base_path ~meta ~stored_answer ~now:(now ()) with
     | Error _ as error ->
       (* Preserve the original error; close is best-effort. *)
       ignore (Keeper_chat_operation_store.close store : (unit, _) result);
       error
     | Ok (opened, interrupted) ->
       Keeper_operation_runner.project_interrupted_at_start ~operation_runner ~keeper_name store interrupted;
       Ok opened)
;;

(* An inherited call this settlement does not close was last
   written by a process that has exited, if the registry says the
   earlier writers did. That covers the calls this settlement
   requeues and the ones an earlier restart requeued that nothing
   claimed, which have no Running row for it to read. [closed] are
   the calls it closed with their operations. *)
let admit_exited_writers (a : Actor.t) ~prior_writers ~closed =
  (match prior_writers with
   | Command.Prior_writers_exited ->
     a.writer_exited_calls <-
       Actor.Call_id_set.union a.writer_exited_calls
         (Actor.Call_id_set.diff a.inherited_calls closed)
   | Command.Prior_writers_unproven -> ());
  a.inherited_calls <- Actor.Call_id_set.empty
;;

let observe_journal a ~journal_terminal (observed : Settlement.restart_native_call) =
  let terminal = journal_terminal observed in
  (match terminal with
   | Ok _ -> ()
   | Error detail ->
     Log.Keeper.warn ~keeper_name:(Actor.keeper_name a)
       "restart journal read failed operation=%s: %s"
       (Operation_id.to_string observed.operation.operation_id) detail);
  observed, terminal
;;

let settle_pending (a : Actor.t) ~prior_writers ~journal_terminal pending =
  let open Result.Syntax in
  let keeper_name = Actor.keeper_name a in
  let run ~label f = Store.run a ~label f |> Result.map_error (Store.record_error a) in
  let observations = List.map (observe_journal a ~journal_terminal) pending in
  let settlement_now = a.now () in
  let* interrupted =
    run ~label:"complete Keeper restart settlement" (fun store ->
      Settlement.settle_running_without_executor_with_journal_terminal
        ~observations ~cause:Settlement.After_process_restart store ~now:settlement_now) in
  Store.release_committed_checkpoints a;
  let* projection = Store.read_projection a in
  let+ failed =
    run ~label:"read committed restart failures" (fun store ->
      Keeper_operation_inventory.interrupted_batches store interrupted) in
  let interrupted_here (observed : Settlement.restart_native_call) =
    List.exists (fun (operation : Chat_operation.t) ->
        Operation_id.equal operation.operation_id observed.operation.operation_id) interrupted in
  let closed =
    List.filter_map (fun ((observed : Settlement.restart_native_call), terminal) ->
      match terminal with
      | Ok None -> None
      | Ok (Some (_ : Agent_core.Agent.execution_terminal_disposition)) | Error (_ : string) ->
        Some observed.call.Keeper_native_call.call_id)
      observations
    |> Actor.Call_id_set.of_list
  in
  admit_exited_writers a ~prior_writers ~closed;
  Keeper_operation_inventory.log_restart_settlement ~keeper_name ~observations ~interrupted_here;
  a.pending_restart_calls <- [];
  Store.publish_queue_change a projection;
  Keeper_operation_runner.project_interrupted_by_restart ~operation_runner:a.operation_runner
    ~keeper_name failed;
  failed
;;

let settle (a : Actor.t) ~prior_writers ~journal_terminal =
  match a.pending_restart_calls with
  | [] ->
    admit_exited_writers a ~prior_writers ~closed:Actor.Call_id_set.empty;
    Ok []
  | pending ->
    (try settle_pending a ~prior_writers ~journal_terminal pending with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Error (Keeper_owner_error.Store_unavailable
         ("restart journal settlement raised: " ^ Printexc.to_string exn)))
;;

let complete (a : Actor.t) ~prior_writers ~journal_terminal ~answer =
  if Option.is_some (Actor.turn_in_flight a) && a.pending_restart_calls <> []
  then (
    answer (Error (Keeper_owner_error.Operation_rejected Keeper_chat_operation_store.Native_call_unsettled));
    Actor.Take_next)
  else
    match settle a ~prior_writers ~journal_terminal with
    | Ok _ as response ->
      answer response;
      Keeper_owner_slot.start_next_turn a;
      Actor.Take_next
    | Error _ as response ->
      (* No child owns this handle. Match failed initial startup:
         close it and let the registry fence only this exact Owner. The Owner
         leaves the drain rather than looping: with this handle closed, no
         queued or future command can be answered. *)
      (match Store.run a ~label:"close failed startup operation store" Keeper_chat_operation_store.close with
       | Ok () -> ()
       | Error error -> Log.Keeper.error ~keeper_name:(Actor.keeper_name a)
           "startup operation store close failed: %s"
           (Keeper_chat_operation_store.error_to_string error));
      answer response;
      Actor.Stop_draining
;;
