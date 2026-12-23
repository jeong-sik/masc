type pending_request =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }

type failure =
  | Durable_meta_read_failed of string
  | Durable_meta_missing
  | Durable_owner_not_paused
  | Registry_owner_not_paused of Keeper_state_machine.phase
  | Queue_replay_failed of string
  | Queue_commit_failed of string
  | Operation_conflict

type success =
  { transition : Keeper_registry_event_queue.transition_result
  ; reservation_release : Keeper_lifecycle_reservation.release_outcome option
  }

type error =
  | Admission_busy of Keeper_turn_slot.autonomous_block
  | Owner_unavailable of string
  | Reservation_conflict of Keeper_lifecycle_reservation.snapshot
  | Failed of
      { cause : failure
      ; reservation_release : Keeper_lifecycle_reservation.release_outcome option
      }

let failure_to_string = function
  | Durable_meta_read_failed detail -> "durable Keeper metadata read failed: " ^ detail
  | Durable_meta_missing -> "durable Keeper metadata is missing"
  | Durable_owner_not_paused -> "durable Keeper owner is not paused"
  | Registry_owner_not_paused phase ->
    Printf.sprintf
      "live Keeper owner is not paused: phase=%s"
      (Keeper_state_machine.phase_to_string phase)
  | Queue_replay_failed detail -> "accepted cancellation replay failed: " ^ detail
  | Operation_conflict -> "cancellation operation ID is reserved or already in use"
  | Queue_commit_failed detail -> "accepted cancellation commit failed: " ^ detail
;;

let error_to_string = function
  | Admission_busy block ->
    Printf.sprintf
      "keeper_owner_busy: operation=cancel_pending %s"
      (Keeper_turn_slot.autonomous_block_to_string block)
  | Owner_unavailable detail -> "Keeper owner unavailable: " ^ detail
  | Reservation_conflict owner ->
    "Keeper lifecycle reservation conflict: "
    ^ Keeper_lifecycle_reservation.snapshot_to_string owner
  | Failed { cause; reservation_release } ->
    (match reservation_release with
     | None -> failure_to_string cause
     | Some release ->
       Printf.sprintf
         "%s; reservation_release=%s"
         (failure_to_string cause)
         (Keeper_lifecycle_reservation.release_outcome_to_string release))
;;

let cancellation_of_pending_request (request : pending_request) :
  Keeper_registry_event_queue.accepted_cancellation
  =
  { source = request.source
  ; source_incarnation = request.source_incarnation
  ; operator_operation_id = request.operator_operation_id
  ; reason = request.reason
  }
;;

let replay_committed ~base_path ~keeper_name replay =
  match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
  | Error detail -> Error (Queue_replay_failed detail)
  | Ok state ->
    (match replay state with
     | Error detail -> Error (Queue_replay_failed detail)
     | Ok None -> Ok (`Absent state)
     | Ok (Some (receipt : Keeper_event_queue_state.transition_receipt)) ->
       if
         List.exists
           (fun (entry : Keeper_event_queue_state.outbox_entry) ->
              String.equal
                entry.receipt.transition_id
                receipt.transition_id)
           (Keeper_event_queue_state.transition_outbox state)
       then Ok (`Unprojected receipt)
       else Ok (`Projected receipt))
;;

let project_transition_outbox_if_pending ~base_path ~keeper_name result =
  let project (receipt : Keeper_event_queue_state.transition_receipt) =
    match
      Keeper_reaction_ledger.project_event_queue_transition_outbox_result
        ~base_path
        ~keeper_name
        ~expected_transition_id:receipt.transition_id
    with
    | Ok () -> result
    | Error detail ->
      Keeper_registry_event_queue.Transition_committed_followup_failed
        { receipt; stage = `Projection; detail }
  in
  match result with
  | Keeper_registry_event_queue.Transition_committed_followup_failed _ -> result
  | Keeper_registry_event_queue.Transition_applied receipt -> project receipt
  | Keeper_registry_event_queue.Transition_already_applied receipt ->
    (match
       Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
     with
     | Error detail ->
       Keeper_registry_event_queue.Transition_committed_followup_failed
         { receipt; stage = `Projection; detail }
     | Ok state ->
       if
         List.exists
           (fun (entry : Keeper_event_queue_state.outbox_entry) ->
              String.equal entry.receipt.transition_id receipt.transition_id)
           (Keeper_event_queue_state.transition_outbox state)
       then project receipt
       else result)
;;

let validate_durable_owner config ~keeper_name =
  match Keeper_meta_store.read_meta config keeper_name with
  | Error detail -> Error (Durable_meta_read_failed detail)
  | Ok None -> Error Durable_meta_missing
  | Ok (Some meta) when not (String.equal meta.name keeper_name) ->
    Error (Durable_meta_read_failed "metadata belongs to a different Keeper")
  | Ok (Some meta) ->
    (match
       Keeper_lifecycle_admission.state
         ~paused:meta.paused
         ~latched_reason:meta.latched_reason
     with
     | Keeper_lifecycle_admission.Active -> Error Durable_owner_not_paused
     | Keeper_lifecycle_admission.Paused _ -> Ok meta)
;;

let validate_registry_owner ~base_path ~keeper_name =
  match Keeper_registry.get ~base_path keeper_name with
  | None -> Ok ()
  | Some entry
    when (not entry.meta.paused) || entry.phase <> Keeper_state_machine.Paused ->
    Error (Registry_owner_not_paused entry.phase)
  | Some _ -> Ok ()
;;

let run config ~keeper_name commit =
  let base_path = config.Workspace.base_path in
  match
    validate_durable_owner
      config
      ~keeper_name
  with
  | Error _ as error -> error
  | Ok durable_meta ->
    (match
       validate_registry_owner ~base_path ~keeper_name
     with
     | Error _ as error -> error
     | Ok () ->
       (match commit () with
        | Ok (Some result) -> Ok result
        | Ok None -> Error Operation_conflict
        | Error detail -> Error (Queue_commit_failed detail)))
;;

let cancel_with_lifecycle
      config
      ~keeper_name
      ~replay
      ~commit
  =
  let base_path = config.Workspace.base_path in
  let finish token outcome =
    let reservation_release = Keeper_lifecycle_reservation.release token in
    match outcome with
    | Ok transition -> Ok { transition; reservation_release = Some reservation_release }
    | Error cause ->
      Error (Failed { cause; reservation_release = Some reservation_release })
  in
  let acquire () =
    match
      Keeper_lifecycle_reservation.acquire
        ~base_path
        ~keeper_name
        ~purpose:Keeper_lifecycle_reservation.Paused_work_disposition
    with
    | Error (Keeper_lifecycle_reservation.Already_reserved owner) ->
      Error (Reservation_conflict owner)
    | Ok token ->
      (try
         match replay_committed ~base_path ~keeper_name replay with
         | Error cause -> finish token (Error cause)
         | Ok (`Projected receipt) ->
           finish token (Ok (Keeper_registry_event_queue.Transition_already_applied receipt))
         | Ok (`Unprojected receipt) ->
           finish
             token
             (Ok
                (project_transition_outbox_if_pending
                   ~base_path
                   ~keeper_name
                   (Keeper_registry_event_queue.Transition_already_applied receipt)))
         | Ok (`Absent state) ->
           finish
             token
             (run config ~keeper_name (fun () -> commit state)
              |> Result.map
                   (project_transition_outbox_if_pending
                      ~base_path
                      ~keeper_name))
       with
       | exn ->
         let bt = Printexc.get_raw_backtrace () in
         let release =
           match Fs_compat.execution_context () with
           | Fs_compat.Eio_fiber ->
             Eio.Cancel.protect (fun () -> Keeper_lifecycle_reservation.release token)
           | Fs_compat.Non_eio -> Keeper_lifecycle_reservation.release token
         in
         (match release with
          | Keeper_lifecycle_reservation.Released -> ()
          | Keeper_lifecycle_reservation.Release_missing
          | Keeper_lifecycle_reservation.Release_not_owner _ ->
            Log.Keeper.error
              "paused cancellation exception release failed keeper=%s outcome=%s"
              keeper_name
              (Keeper_lifecycle_reservation.release_outcome_to_string release));
         Printexc.raise_with_backtrace exn bt)
  in
  match replay_committed ~base_path ~keeper_name replay with
  | Error cause -> Error (Failed { cause; reservation_release = None })
  | Ok (`Projected receipt) ->
    Ok
      { transition = Keeper_registry_event_queue.Transition_already_applied receipt
      ; reservation_release = None
      }
  | Ok (`Unprojected _ | `Absent _) ->
    (match
       Keeper_owner_registry.run_maintenance_if_idle
         ~base_path
         ~keeper_name
         acquire
     with
     | Ok (`Ran outcome) -> outcome
     | Ok (`Busy block) -> Error (Admission_busy block)
     | Error error ->
       Error
         (Owner_unavailable (Keeper_owner_registry.command_error_to_string error)))
;;

let cancel_pending config ~keeper_name (request : pending_request) =
  if not (Keeper_event_queue_operation_id.is_operator ~keeper_name request.operator_operation_id)
  then Error (Failed {cause = Operation_conflict; reservation_release = None})
  else
    let cancellation = cancellation_of_pending_request request in
    cancel_with_lifecycle
      config
      ~keeper_name
      ~replay:
        (Keeper_event_queue_state.accepted_pending_cancellation_replay cancellation)
      ~commit:(fun state ->
        Keeper_paused_work_disposition_receipt.with_queue_operation
          config ~state ~keeper_name ~operator_operation_id:cancellation.operator_operation_id
          (fun () ->
             Keeper_registry_event_queue.cancel_pending_accepted_result
               ~base_path:config.Workspace.base_path
               keeper_name
               ~applied_at:(Time_compat.now ())
               ~cancellation))
;;
