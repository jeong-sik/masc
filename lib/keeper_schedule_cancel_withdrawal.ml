module Persistence = Keeper_event_queue_persistence
module State = Keeper_event_queue_state
module Store = Schedule_store

open Result.Syntax

let matches schedule_id (source : Keeper_event_queue.stimulus) =
  match source.payload with
  | Schedule_due wake -> String.equal schedule_id wake.schedule_id
  | Bootstrap | Board_routing_pending _ | Board_signal _ | Board_attention _ | Fusion_completed _
  | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
  | Delegate_completed _ | Composition_completed _ | Tool_result_ready _
  | Owned_job_completed _ | Check_run_finished _ | Fork_completed _ | Task_outcome _ | Patchbay_event _ -> false
;;

let discover ~base_path ~check =
  let discovery = Persistence.discover_keeper_names_with_durable_state ~base_path in
  match discovery.issues with
  | [] -> Ok discovery.keeper_names
  | Persistence.Discovery_unavailable { directory_entry; detail } :: _ ->
    Error (Store.Discovery_unavailable { check; directory_entry; detail })
  | Persistence.Invalid_keeper_directory { directory_entry; detail } :: _ ->
    Error (Store.Invalid_keeper_directory { check; directory_entry; detail })
;;

let inspect ~base_path ~schedule_id ~check keeper_name =
  let* view =
    Persistence.delivery_view_result ~base_path ~keeper_name ~order:`Queue
    |> Result.map_error (fun detail -> Store.Keeper_queue_unreadable { check; keeper_name; detail })
  in
  let transfer_pending =
    List.exists
      (fun (entry : State.outbox_entry) ->
         match entry.receipt.transition with
         | Transfer_accepted transfer -> matches schedule_id transfer.source
         | Cancel_accepted _ | Ack_source_terminal _ -> false)
      (State.transition_outbox view.state)
  in
  if transfer_pending
  then Error (Store.Keeper_transfer_pending { check; keeper_name })
  else
    match List.find_opt (fun ((s : State.pending_selection), _) ->
      matches schedule_id s.source) view.held with
    | Some (_, detail) -> Error (Store.Keeper_queue_unreadable { check; keeper_name; detail })
    | None -> Ok view.deliverable
;;

let run config (request : Schedule_domain.schedule_request)
      (cancellation : Schedule_domain.cancellation)
  =
  (* The caller holds the schedule ledger lock. Every composed transfer and
     transfer recovery holds that same lock through target projection, after
     acquiring its ordered intake fences. This callback must never acquire
     intake fences or run recovery: an unfinished transfer is a retryable
     refusal, and partial withdrawals remain durable if a later step fails. *)
  let base_path = config.Workspace.base_path in
  let schedule_id = request.schedule_id in
  let* owners = discover ~base_path ~check:Store.Before_withdrawal in
  let* () =
    List.fold_left
      (fun result keeper_name ->
         let* () = result in
         inspect ~base_path ~schedule_id ~check:Store.Before_withdrawal keeper_name
         |> Result.map (fun _ -> ()))
      (Ok ()) owners
  in
  let* () =
    List.fold_left
      (fun result keeper_name ->
         let* () = result in
         Keeper_registry_event_queue.cancel_scheduled_wakes_result
           ~base_path keeper_name ~applied_at:(Time_compat.now ())
           ~schedule_ids:[schedule_id]
           ~reason:(Printf.sprintf "schedule %s cancelled by %s: %s"
                      schedule_id cancellation.cancelled_by.id cancellation.reason)
         |> Result.map (fun _ -> ())
         |> Result.map_error (fun detail -> Store.Keeper_withdrawal_failed { keeper_name; detail }))
      (Ok ()) owners
  in
  (* Re-discover and re-read authority after every exact transition. ACK or
     reprioritization may win the queue lock, changing the selected revision;
     an already-left result alone cannot prove the public schedule is empty. *)
  let* owners = discover ~base_path ~check:Store.After_withdrawal in
  List.fold_left
    (fun result keeper_name ->
       let* () = result in
       let* pending = inspect ~base_path ~schedule_id ~check:Store.After_withdrawal keeper_name in
       if List.exists (fun (selection : State.pending_selection) ->
           matches schedule_id selection.source) pending
       then Error (Store.Keeper_wake_still_pending { keeper_name })
       else Ok ())
    (Ok ()) owners
;;
