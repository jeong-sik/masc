(** Per-keeper event-queue access.

    Extracted from keeper_registry.ml (lines 1854-1900) as part of the
    godfile decomp campaign. Each [registry_entry] holds its Keeper's
    [event_queue] cell ({!Keeper_event_queue_cells}). The durable state
    ({!Keeper_event_queue_schema.state}) is the mutation authority; these wrappers publish its pending projection
    to that cell only after commit, under the queue owner lock. No coupling to
    the central registry Atomic state primitive. *)

let notify_waiting_inventory name =
  Keeper_waiting_inventory_broadcast.changed ~keeper_name:name ~source:Event_queue
;;

let notify_pending ~base_path name =
  notify_waiting_inventory name;
  Keeper_working_context_signal.changed ~base_path ~keeper_name:name
;;

let publish_pending ~base_path name pending =
  Keeper_event_queue_cells.publish ~base_path name pending;
  notify_pending ~base_path name
;;

type accepted_cancellation = Keeper_event_queue_persistence.accepted_cancellation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }

type accepted_transfer = Keeper_event_queue_persistence.accepted_transfer =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  }

type source_terminal_receipt = Keeper_event_queue_persistence.source_terminal_receipt =
  | Hitl_terminal of Keeper_event_queue.hitl_resolution
  | Turn_completed

type accepted_source_terminal = Keeper_event_queue_persistence.accepted_source_terminal =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; source_receipt : source_terminal_receipt
  }

type transition = Keeper_event_queue_persistence.transition =
  | Cancel_accepted of accepted_cancellation
  | Transfer_accepted of accepted_transfer
  | Ack_source_terminal of accepted_source_terminal

type transition_receipt = Keeper_event_queue_persistence.transition_receipt
type outbox_entry = Keeper_event_queue_persistence.outbox_entry

type transition_result = Keeper_event_queue_persistence.transition_result =
  | Transition_applied of transition_receipt
  | Transition_already_applied of transition_receipt
  | Transition_committed_followup_failed of
      { receipt : transition_receipt
      ; stage : Keeper_event_queue_persistence.followup_stage
      ; detail : string
      }

type transfer_pending_error =
  | Transfer_pending_storage_error of string
  | Transfer_pending_shutdown_reserved of Keeper_shutdown_types.Operation_id.t

let transfer_pending_error_to_string = function
  | Transfer_pending_storage_error detail -> detail
  | Transfer_pending_shutdown_reserved operation_id ->
    Printf.sprintf
      "source Keeper shutdown owns durable transfer intake operation=%s"
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
;;

type source_ack_result =
  | Acked of transition_receipt
  | Already_acked of transition_receipt
  | Ack_committed_followup_failed of
      { receipt : transition_receipt
      ; stage : Keeper_event_queue_persistence.followup_stage
      ; detail : string
      }

type turn_ack_result =
  | Turn_source_acked of source_ack_result
  | Turn_selection_withdrawn

(* A source has not settled while its exact reaction evidence is still waiting
   in the transition outbox: the next terminal ACK is deliberately rejected in
   that state. Complete the existing handoff on the owner-facing path instead
   of making the next Keeper turn wait for the maintenance sweep. *)
let project_source_ack_receipt
      ~base_path
      ~keeper_name
      (receipt : Keeper_event_queue_state.transition_receipt)
      success
  =
  match
    Keeper_reaction_ledger.project_event_queue_transition_outbox_result
      ~base_path
      ~keeper_name
      ~expected_transition_id:
        receipt.Keeper_event_queue_state.transition_id
  with
  | Ok () -> Ok (success receipt)
  | Error detail ->
    Ok
      (Ack_committed_followup_failed
         { receipt; stage = `Projection; detail })
;;

let project_source_ack_result ~base_path ~keeper_name result =
  match result with
  | Error _ as error -> error
  | Ok (Transition_applied receipt) ->
    project_source_ack_receipt
      ~base_path
      ~keeper_name
      receipt
      (fun receipt -> Acked receipt)
  | Ok (Transition_already_applied receipt) ->
    project_source_ack_receipt
      ~base_path
      ~keeper_name
      receipt
      (fun receipt -> Already_acked receipt)
  | Ok (Transition_committed_followup_failed { receipt; stage; detail }) ->
    Ok (Ack_committed_followup_failed { receipt; stage; detail })
;;

let project_turn_terminal_result ~base_path ~keeper_name = function
  | Error _ as error -> error
  | Ok Keeper_event_queue_persistence.Turn_selection_withdrawn ->
    Ok Turn_selection_withdrawn
  | Ok (Keeper_event_queue_persistence.Turn_terminal_committed result) ->
    project_source_ack_result ~base_path ~keeper_name (Ok result)
    |> Result.map (fun ack -> Turn_source_acked ack)
;;

let enqueue_if_missing stimulus queue =
  Ok
    (if Keeper_event_queue.contains queue stimulus
     then queue
     else Keeper_event_queue.enqueue queue stimulus)
;;

let enqueue_external_decision stimulus queue =
  (* A retry can meet a verdict written before verdict producers adopted their
     wake policy. Compare that policy while retaining the committed source and
     its exact ACK identity. Other inputs keep their recorded urgency. *)
  let delivery_source source =
    { source with Keeper_event_queue.urgency = Keeper_stimulus_wake_policy.effective_urgency source }
  in
  match Keeper_event_queue.find_by_post_id queue stimulus.Keeper_event_queue.post_id with
  | None -> Ok (Keeper_event_queue.enqueue queue stimulus)
  | Some committed
    when Keeper_event_queue.stimulus_identity_equal
           (delivery_source committed) (delivery_source stimulus) ->
    Ok queue
  | Some _ ->
    Error
      (Printf.sprintf
         "conflicting durable stimulus already exists for post_id=%s"
         stimulus.post_id)
;;

type durable_intake_error =
  | Durable_intake_token_not_live
  | Durable_intake_held_elsewhere
  | Durable_intake_shutdown_reserved of Keeper_shutdown_types.Operation_id.t

let durable_intake_error_to_string = function
  | Durable_intake_token_not_live ->
    "durable intake token is not live for this Keeper"
  | Durable_intake_held_elsewhere ->
    "the Keeper's own process holds its queue, and this change does not reach it"
  | Durable_intake_shutdown_reserved operation_id ->
    Printf.sprintf
      "keeper durable intake rejected by shutdown operation=%s"
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
;;

let with_durable_intake
      ?intake_token
      ~base_path
      ~keeper_name
      operation
  =
  if Option.is_some (Keeper_stimulus_delivery.find ~base_path ~keeper_name)
  then Error Durable_intake_held_elsewhere
  else
  match intake_token with
  | Some token ->
    if
      Keeper_shutdown_intake_fence.intake_token_matches
        token
        ~base_path
        ~keeper_name
    then Ok (operation ())
    else Error Durable_intake_token_not_live
  | None ->
    (match
       Keeper_shutdown_intake_fence.run_durable_intake_if_open
         ~base_path
         ~keeper_name
         (fun _intake_token -> Ok (operation ()))
     with
     | Keeper_shutdown_intake_fence.Intake_committed result -> result
     | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
       Error (Durable_intake_shutdown_reserved operation_id))
;;

let answer_to_result : Keeper_stimulus_delivery.answer -> (unit, string) result = function
  | Queued | Already_present | Already_retired -> Ok ()
  | Shutdown_reserved operation_id ->
    Error (durable_intake_error_to_string (Durable_intake_shutdown_reserved operation_id))
  | Receipt_unavailable detail | Identity_conflict detail | Storage_error detail -> Error detail
;;

(* The Keeper's own process has the queue, or this one does. *)
let where_the_queue_is ~base_path name admission stimulus ~elsewhere ~here =
  match Keeper_stimulus_delivery.find ~base_path ~keeper_name:name with
  | None -> here ()
  | Some deliver ->
    (match deliver admission stimulus with
     | Some answer -> elsewhere answer
     | None -> here ())
;;

let commit_pending ~base_path name update =
  let open Result.Syntax in
  let* owner =
    Keeper_event_queue_persistence.resolve_owner_identity ~base_path ~keeper_name:name
    |> Result.map_error Keeper_event_queue_persistence.owner_identity_error_to_string
  in
  Keeper_event_queue_persistence.update_checked_for_owner
    owner ~after_commit:(publish_pending ~base_path name) update
;;

let enqueue_unfenced ~base_path name stimulus =
  if Option.is_none (Keeper_registry.get ~base_path name)
  then
    Log.Keeper.info
      "registry: enqueue_event name=%s base_path=%s: keeper not registered; persisting stimulus for replay"
      name
      base_path;
  commit_pending ~base_path name (enqueue_if_missing stimulus)
;;

let enqueue ?intake_token ~base_path name stimulus =
  match
    where_the_queue_is ~base_path name Any stimulus
      ~elsewhere:(fun answer -> Ok (answer_to_result answer))
      ~here:(fun () ->
        with_durable_intake
          ?intake_token
          ~base_path
          ~keeper_name:name
          (fun () -> enqueue_unfenced ~base_path name stimulus))
  with
  | Ok (Ok ()) -> ()
  | Ok (Error message) ->
    Log.Keeper.error
      "registry: durable enqueue failed name=%s base_path=%s post_id=%s: %s"
      name
      base_path
      stimulus.Keeper_event_queue.post_id
      message
  | Error error ->
    Log.Keeper.error
      "registry: durable enqueue failed name=%s base_path=%s post_id=%s: %s"
      name
      base_path
      stimulus.Keeper_event_queue.post_id
      (durable_intake_error_to_string error)
;;

let enqueue_for_entry (entry : Keeper_registry.registry_entry) stimulus =
  let base_path = Keeper_registry.Registry_base_path.of_entry entry in
  let name = entry.name in
  let here () =
    match
    Keeper_shutdown_intake_fence.run_durable_intake_if_open_for_base_path
      ~base_path ~keeper_name:name (fun _ ->
        Keeper_event_queue_persistence.update_checked_for_owner entry.event_queue_owner
          ~after_commit:(fun pending ->
            Keeper_event_queue_cells.publish_for_base_path ~base_path name pending;
            notify_waiting_inventory name;
            Keeper_working_context_signal.changed_for_entry entry)
          (enqueue_if_missing stimulus))
    with
    | Keeper_shutdown_intake_fence.Intake_committed result -> result
    | Intake_shutdown_reserved operation_id ->
      Error (durable_intake_error_to_string (Durable_intake_shutdown_reserved operation_id))
  in
  match
    where_the_queue_is ~base_path:entry.base_path name Any stimulus
      ~elsewhere:answer_to_result ~here
  with
  | Ok () -> ()
  | Error message ->
    Log.Keeper.error
      "registry: durable enqueue failed name=%s base_path=%s post_id=%s: %s"
      name entry.base_path stimulus.Keeper_event_queue.post_id message
;;

let enqueue_durable_result_unfenced ~base_path name stimulus =
  commit_pending ~base_path name (enqueue_external_decision stimulus)
;;

let enqueue_durable_result ?intake_token ~base_path name stimulus =
  where_the_queue_is ~base_path name External_decision stimulus ~elsewhere:answer_to_result
    ~here:(fun () ->
      match
        with_durable_intake
          ?intake_token
          ~base_path
          ~keeper_name:name
          (fun () -> enqueue_durable_result_unfenced ~base_path name stimulus)
      with
      | Ok result -> result
      | Error error -> Error (durable_intake_error_to_string error))
;;

type verdict_publication =
  | Pending_verdict of (unit -> unit)
  | Settled_verdict

let enqueue_verdict_deferred_notifications_result ?intake_token ~base_path name stimulus =
  let publish () =
    Keeper_event_queue_persistence.enqueue_verdict_result
      ~retained_verdict:(Keeper_reaction_ledger.retained_verdict_result
                             ~base_path ~keeper_name:name)
      ~base_path ~keeper_name:name
      ~after_commit:(Keeper_event_queue_cells.publish ~base_path name) stimulus
    |> Result.map (function
      | Keeper_event_queue_persistence.Verdict_pending ->
        Pending_verdict (fun () -> notify_pending ~base_path name)
      | Keeper_event_queue_persistence.Verdict_settled -> Settled_verdict)
  in
  where_the_queue_is ~base_path name Verdict stimulus
    ~elsewhere:(function
      | Already_retired -> Ok Settled_verdict
      (* Its process tells the readers of the queue. *)
      | (Queued | Already_present | Shutdown_reserved _ | Receipt_unavailable _
        | Identity_conflict _ | Storage_error _) as answer ->
        Result.map (fun () -> Pending_verdict Fun.id) (answer_to_result answer))
    ~here:(fun () ->
      match with_durable_intake ?intake_token ~base_path ~keeper_name:name publish with
      | Ok result -> result
      | Error error -> Error (durable_intake_error_to_string error))
;;

type enqueue_if_missing_durable_result =
  | Enqueued
  | Already_present
  | Already_retired
  | Receipt_unavailable of string
  | Identity_conflict of string
  | Storage_error of string

let enqueue_if_missing_durable_result_unfenced ~base_path ~event_id name stimulus =
  match Keeper_event_queue_persistence.enqueue_board_result ~base_path ~keeper_name:name
          ~retained_board:(Keeper_reaction_ledger.retained_board_result ~base_path ~keeper_name:name)
          ~event_id ~after_commit:(publish_pending ~base_path name)
          ~refresh:(Keeper_event_queue_cells.publish ~base_path name) stimulus with
  | Ok Board_enqueued -> Enqueued
  | Ok Board_present -> Already_present
  | Ok Board_retired -> Already_retired
  | Ok (Board_receipt_unavailable detail) -> Receipt_unavailable detail
  | Ok Board_conflict -> Identity_conflict "invalid or conflicting Board attention candidate"
  | Error detail -> Storage_error detail
;;

let enqueue_if_missing_durable_result
      ?intake_token
      ~base_path
      ~event_id
      name
      stimulus
  =
  where_the_queue_is ~base_path name (Board_event event_id) stimulus
    ~elsewhere:(function
      | Queued -> Enqueued
      | Already_present -> Already_present
      | Already_retired -> Already_retired
      | Receipt_unavailable detail -> Receipt_unavailable detail
      | Identity_conflict detail -> Identity_conflict detail
      | Storage_error detail -> Storage_error detail
      | Shutdown_reserved operation_id ->
        Storage_error
          (durable_intake_error_to_string (Durable_intake_shutdown_reserved operation_id)))
    ~here:(fun () ->
      match
        with_durable_intake
          ?intake_token
          ~base_path
          ~keeper_name:name
          (fun () ->
             enqueue_if_missing_durable_result_unfenced
               ~base_path
               ~event_id
               name
               stimulus)
      with
      | Ok result -> result
      | Error error -> Storage_error (durable_intake_error_to_string error))
;;

type enqueue_stimulus_durable_result =
  | Stimulus_enqueued
  | Stimulus_already_present
  | Stimulus_shutdown_reserved of Keeper_shutdown_types.Operation_id.t
  | Stimulus_storage_error of string

let shutdown_reserved_detail operation_id =
  durable_intake_error_to_string (Durable_intake_shutdown_reserved operation_id)
;;

(* A shutdown that holds the intake stops the call before the queue is read or
   written: the store is not at fault, so the refusal keeps its operation id
   instead of becoming storage-failure text. A token that is not live stays
   text: the fence token the caller presented was released or belongs to
   another intake slot, which says nothing about this Keeper's lifecycle. *)
let stimulus_intake_refused = function
  | Durable_intake_shutdown_reserved operation_id ->
    Stimulus_shutdown_reserved operation_id
  | (Durable_intake_token_not_live | Durable_intake_held_elsewhere) as error ->
    Stimulus_storage_error (durable_intake_error_to_string error)
;;

type transfer_target_error =
  | Transfer_target_name_mismatch of
      { expected : string
      ; actual : string
      }
  | Transfer_target_metadata_read_failed of string
  | Transfer_target_metadata_absent
  | Transfer_target_trace_changed

let transfer_target_error_to_string = function
  | Transfer_target_name_mismatch { expected; actual } ->
    Printf.sprintf
      "transfer target Keeper mismatch: expected=%s actual=%s"
      expected
      actual
  | Transfer_target_metadata_read_failed detail ->
    "target Keeper metadata read failed: " ^ detail
  | Transfer_target_metadata_absent -> "target Keeper metadata is absent"
  | Transfer_target_trace_changed -> "target Keeper trace identity changed"
;;

type transfer_projection_result =
  | Transfer_projection_committed
  | Transfer_projection_already_committed
  | Transfer_projection_storage_error of string
  | Transfer_projection_target_unavailable of transfer_target_error
  | Transfer_projection_shutdown_reserved of Keeper_shutdown_types.Operation_id.t

let confirm_pending_stimulus_result ?intake_token ~base_path name ~source_incarnation source =
  let confirm () =
    Keeper_event_queue_persistence.confirm_pending_result
      ~base_path ~keeper_name:name ~source_incarnation
      ~after_commit:(publish_pending ~base_path name)
      ~refresh:(Keeper_event_queue_cells.publish ~base_path name)
      source
  in
  match with_durable_intake ?intake_token ~base_path ~keeper_name:name confirm with
  | Ok result -> result
  | Error error -> Error (durable_intake_error_to_string error)
;;

let enqueue_stimulus_durable_result_unfenced ~base_path name stimulus =
  match
    Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
      ~base_path
      ~keeper_name:name
      ~after_commit:(publish_pending ~base_path name)
      stimulus
  with
  | Ok Keeper_event_queue_persistence.Enqueued -> Stimulus_enqueued
  | Ok Keeper_event_queue_persistence.Already_present -> Stimulus_already_present
  | Error detail -> Stimulus_storage_error detail
;;

let stimulus_answered : Keeper_stimulus_delivery.answer -> enqueue_stimulus_durable_result
  = function
  | Queued -> Stimulus_enqueued
  | Already_present | Already_retired -> Stimulus_already_present
  | Shutdown_reserved operation_id -> Stimulus_shutdown_reserved operation_id
  | Receipt_unavailable detail | Identity_conflict detail | Storage_error detail ->
    Stimulus_storage_error detail
;;

let enqueue_stimulus_durable_result
      ?intake_token
      ~base_path
      name
      stimulus
  =
  where_the_queue_is ~base_path name Any stimulus ~elsewhere:stimulus_answered
    ~here:(fun () ->
      match
        with_durable_intake
          ?intake_token
          ~base_path
          ~keeper_name:name
          (fun () -> enqueue_stimulus_durable_result_unfenced ~base_path name stimulus)
      with
      | Ok result -> result
      | Error error -> stimulus_intake_refused error)
;;

type 'a stimulus_admission_result =
  | Admission_completed of 'a
  | Admission_shutdown_reserved of Keeper_shutdown_types.Operation_id.t
  | Admission_storage_error of string

let with_stimulus_admission ~base_path name f =
  match
    with_durable_intake ~base_path ~keeper_name:name (fun () ->
      Keeper_event_queue_persistence.with_stimulus_admission
        ~after_commit:(publish_pending ~base_path name)
        ~base_path ~keeper_name:name f)
  with
  | Ok (Ok value) -> Admission_completed value
  | Ok (Error detail) -> Admission_storage_error detail
  | Error (Durable_intake_shutdown_reserved operation_id) ->
    Admission_shutdown_reserved operation_id
  | Error ((Durable_intake_token_not_live | Durable_intake_held_elsewhere) as error) ->
    Admission_storage_error (durable_intake_error_to_string error)
;;

let enqueue_tool_results ~intake_token ~base_path name results =
  with_durable_intake ~intake_token ~base_path ~keeper_name:name (fun () ->
    Keeper_event_queue_persistence.enqueue_tool_results
      ~after_commit:(publish_pending ~base_path name)
      ~base_path ~keeper_name:name results)
  |> Result.map_error durable_intake_error_to_string
  |> Result.join
;;

type 'a delivery = Ordinary of enqueue_stimulus_durable_result | Claimed of 'a

let earlier_delivery ~not_before ~base_path name stimulus () =
  let open Result.Syntax in
  (* Ownership survives a lost webhook acknowledgement, route removal,
     and a new lifetime for the same Keeper. Check it even on the ordinary
     path, before any fresh claim, under the queue owner lock. *)
  let* held =
    match Keeper_event_queue.patchbay_event stimulus with
    | None -> Ok false
    | Some source when not (Patchbay_signal.is_webhook_event_id source.pe_event_id) -> Ok false
    | Some source ->
      Eio_guard.run_in_systhread ~label:"keeper-panel-ownership" (fun () ->
        Keeper_fork_workspace.panel_claimed ~base_path ~keeper:name ~event:source.pe_event_id)
  in
  if held then Ok true
  else
    Keeper_reaction_ledger.event_queue_delivery_seen_for_source_strict_result
      ~not_before
      ~base_path ~keeper_name:name ~post_id:stimulus.Keeper_event_queue.post_id
      ~stimulus_kind:(Keeper_reaction_ledger.stimulus_kind_of_event_queue stimulus)
    |> Result.map_error Keeper_reaction_ledger.strict_delivery_evidence_error_to_string
;;

let prior_delivery_result ~not_before ~base_path name stimulus =
  Keeper_event_queue_persistence.unique_delivery_seen_result ~base_path ~keeper_name:name
    ~already_delivered:(earlier_delivery ~not_before ~base_path name stimulus) stimulus
;;

let enqueue_or_claim_once_durable_result ~not_before ~base_path name ~claim stimulus =
  let already_delivered = earlier_delivery ~not_before ~base_path name stimulus in
  match with_durable_intake ~base_path ~keeper_name:name
      (fun () ->
        match Keeper_event_queue_persistence.enqueue_or_claim_once_result
            ~already_delivered ~claim ~base_path ~keeper_name:name
            ~after_commit:(publish_pending ~base_path name) stimulus with
        | Ok (Either.Left Keeper_event_queue_persistence.Enqueued) -> Ordinary Stimulus_enqueued
        | Ok (Either.Left Already_present) -> Ordinary Stimulus_already_present
        | Ok (Either.Right receipt) -> Claimed receipt
        | Error detail -> Ordinary (Stimulus_storage_error detail)) with
  | Ok result -> result
  | Error error -> Ordinary (stimulus_intake_refused error)
;;

let enqueue_stimulus_once_durable_result ?(not_before = 0.) ~base_path name stimulus =
  where_the_queue_is ~base_path name (Never_delivered_since not_before) stimulus
    ~elsewhere:stimulus_answered
    ~here:(fun () ->
      match enqueue_or_claim_once_durable_result ~not_before ~base_path name
              ~claim:(fun () -> Ok None) stimulus with
      | Ordinary result | Claimed result -> result)
;;

let validate_transfer_target ~base_path name ~(transfer : accepted_transfer) () =
  if not (String.equal name transfer.to_keeper)
  then Error (Transfer_target_name_mismatch { expected = transfer.to_keeper; actual = name })
  else
    (* On a cold replay large metadata can otherwise submit CPU work to
       the shared worker that is waiting for the same intake fence. *)
    let read () = Keeper_meta_store.read_meta (Workspace.default_config base_path) name in
    match Eio_guard.run_in_systhread ~label:"transfer-target-meta" read with
    | Error detail -> Error (Transfer_target_metadata_read_failed detail)
    | Ok None -> Error Transfer_target_metadata_absent
    | Ok (Some meta) when not (String.equal meta.name name) ->
      Error (Transfer_target_name_mismatch {expected = name; actual = meta.name})
    | Ok (Some meta)
      when not (Keeper_id.Trace_id.equal meta.runtime.trace_id transfer.target_trace_id) ->
      Error Transfer_target_trace_changed
    | Ok (Some _) -> Ok ()
;;

let check_fresh_transfer_result ~intake_token ~base_path ~(transfer : accepted_transfer) =
  let open Result.Syntax in
  let keeper_name = transfer.to_keeper in
  if not (Keeper_shutdown_intake_fence.intake_token_matches intake_token ~base_path ~keeper_name)
  then Error "new transfer requires the target intake fence"
  else
    let* () = validate_transfer_target ~base_path keeper_name ~transfer ()
      |> Result.map_error transfer_target_error_to_string in
    Keeper_event_queue_persistence.check_fresh_transfer_result
      ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name)
      ~base_path ~keeper_name ~transfer
;;

let confirm_bound_transfer_result ~intake_token ~base_path ~(transfer : accepted_transfer) =
  let open Result.Syntax in
  let keeper_name = transfer.to_keeper in
  if not (Keeper_shutdown_intake_fence.intake_token_matches intake_token ~base_path ~keeper_name)
  then Error "transfer confirmation requires the target intake fence"
  else
    let* result =
      Keeper_event_queue_persistence.project_accepted_transfer_guarded_result
        ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name)
        ~authorize_first_projection:(fun () -> Error "target binding is no longer present")
        ~base_path ~keeper_name ~transfer ~after_commit:(publish_pending ~base_path keeper_name) in
    match result with
    | First_projection_rejected detail -> Error detail
    | Transfer_projection_result Transfer_already_projected -> Ok ()
    | Transfer_projection_result Transfer_projected -> Error "confirmation attempted a first projection"
;;

let project_accepted_transfer_durable_result
      ?intake_token
      ~base_path
      name
      ~transfer
  =
  let project () =
    Keeper_event_queue_persistence.project_accepted_transfer_guarded_result
      ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name:name)
      ~authorize_first_projection:(validate_transfer_target ~base_path name ~transfer)
      ~base_path
      ~keeper_name:name
      ~after_commit:(publish_pending ~base_path name)
      ~transfer
  in
  let interpret = function
  | Ok (Keeper_event_queue_persistence.First_projection_rejected detail) ->
    Transfer_projection_target_unavailable detail
  | Ok (Keeper_event_queue_persistence.Transfer_projection_result result) ->
    (match result with
     | Keeper_event_queue_persistence.Transfer_projected ->
       Transfer_projection_committed
     | Keeper_event_queue_persistence.Transfer_already_projected ->
       Transfer_projection_already_committed)
  | Error detail ->
    Transfer_projection_storage_error detail
  in
  match intake_token with
  | Some token ->
    if
      Keeper_shutdown_intake_fence.intake_token_matches
        token
        ~base_path
        ~keeper_name:name
    then interpret (project ())
    else
      Transfer_projection_storage_error
        "target transfer durable intake token is not live for this Keeper"
  | None ->
    (match
       Keeper_shutdown_intake_fence.run_durable_intake_if_open
         ~base_path
         ~keeper_name:name
         (fun _intake_token -> project ())
     with
     | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
       Transfer_projection_shutdown_reserved operation_id
     | Keeper_shutdown_intake_fence.Intake_committed result -> interpret result)
;;

type hitl_resolution_enqueue_error =
  | Hitl_recipient_absent
  | Hitl_enqueue_failed of string

let enqueue_hitl_resolution_durable_result
    ~base_path
    ~keeper_name
    ~approval_id
    ~decision
    ~channel
  =
  let resolution : Keeper_event_queue.hitl_resolution =
    { approval_id; decision; channel }
  in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = Keeper_event_queue.hitl_resolution_post_id resolution
    ; urgency = Keeper_event_queue.Immediate
    ; arrived_at = Time_compat.now ()
    ; payload = Keeper_event_queue.Hitl_resolved resolution
    }
  in
  (* This is the sole carrier of an operator decision and must fail closed:
     a resolution addressed to a Keeper that does not exist can never be
     consumed, so it is reported as [Hitl_recipient_absent] before any
     durable row is written. Generic stimuli take no such check — the queue
     stays an open mailbox. A Keeper mid-shutdown is fenced by the intake
     reservation below, which keeps the delivery replayable until the
     removal either completes or unwinds. Only a missing meta file is an
     absent recipient: a file this binary does not decode as the current
     schema still names a Keeper, so it is a delivery failure the caller
     keeps for replay, not a disposition that retires the delivery. *)
  match
    Keeper_meta_store.read_meta_presence
      (Workspace.default_config base_path)
      keeper_name
  with
  | Error detail -> Error (Hitl_enqueue_failed detail)
  | Ok (Keeper_meta_store.Meta_not_current detail) ->
    Error (Hitl_enqueue_failed ("keeper meta not current: " ^ detail))
  | Ok Keeper_meta_store.Meta_absent -> Error Hitl_recipient_absent
  | Ok (Keeper_meta_store.Meta_present _) ->
    enqueue_durable_result ~base_path keeper_name stimulus
    |> Result.map_error (fun detail -> Hitl_enqueue_failed detail)
;;

let snapshot_result ~base_path name =
  match
    ( Keeper_stimulus_delivery.find ~base_path ~keeper_name:name
    , Keeper_registry.get ~base_path name )
  with
  | None, Some entry -> Ok (Atomic.get entry.event_queue)
  | Some (_ : Keeper_stimulus_delivery.t), _ | None, None ->
    Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:name
;;

let show_stored ~base_path name =
  match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:name with
  | Ok pending -> publish_pending ~base_path name pending
  | Error detail ->
    Log.Keeper.warn ~keeper_name:name "the queue its process wrote is not readable: %s" detail
;;

let durable_state_result ~base_path name =
  Keeper_event_queue_persistence.load_state_result
    ~base_path
    ~keeper_name:name
;;

let reprioritize_pending_result
      ~base_path
      name
      ~selection
      ~urgency
  =
  Keeper_event_queue_persistence.reprioritize_pending_result
    ~base_path
    ~keeper_name:name
    ~selection
    ~urgency
    ~after_commit:(publish_pending ~base_path name)
    ()
;;

let retain_checkpoint_batch_report ~base_path name ~selections =
  Keeper_event_queue_persistence.retain_checkpoint_batch_report
    ~base_path ~keeper_name:name ~selections
    ~after_commit:(publish_pending ~base_path name) ()
;;

let peek_when_result ~base_path name ~now ~ready =
  match Keeper_registry.get ~base_path name with
  | None -> Error (Printf.sprintf "keeper not registered: %s" name)
  | Some _ ->
    Keeper_event_queue_persistence.peek_when_result
      ~base_path
      ~keeper_name:name
      ~now
      ~ready
;;

let pending_selections_result ~base_path name =
  match Keeper_registry.get ~base_path name with
  | None -> Error (Printf.sprintf "keeper not registered: %s" name)
  | Some _ ->
    Keeper_event_queue_persistence.pending_selections_result
      ~base_path
      ~keeper_name:name
;;

let intake_selections_result ~base_path name =
  match Keeper_registry.get ~base_path name with
  | None -> Error (Printf.sprintf "keeper not registered: %s" name)
  | Some _ ->
    let open Result.Syntax in
    let+ view = Keeper_event_queue_persistence.delivery_view_result
        ~base_path ~keeper_name:name ~order:`Intake in
    List.iter (fun ((s : Keeper_event_queue_state.pending_selection), detail) ->
      Log.Keeper.warn ~keeper_name:name "schedule held at intake post_id=%s: %s"
        s.source.post_id detail) view.held;
    view.deliverable
;;

let admitted_selection_standing_result ~base_path name ~selection =
  Keeper_event_queue_persistence.admitted_selection_standing_result
    ~base_path
    ~keeper_name:name
    ~selection
;;

let ack_pending_result ~base_path name ~selection =
  Keeper_event_queue_persistence.ack_pending_result
    ~base_path
    ~keeper_name:name
    ~selection
    ~after_commit:(publish_pending ~base_path name)
    ()
;;

let ack_all_pending_result ~base_path name ~selections =
  Keeper_event_queue_persistence.ack_all_pending_result
    ~base_path
    ~keeper_name:name
    ~selections
    ~after_commit:(publish_pending ~base_path name)
    ()
;;

let ack_pending_unless_result ~base_path name ~selection ~withhold =
  Keeper_event_queue_persistence.ack_pending_unless_result
    ~base_path
    ~keeper_name:name
    ~selection
    ~withhold
    ~after_commit:(publish_pending ~base_path name)
    ()
;;

let cancel_pending_accepted_result
      ~base_path
      name
      ~applied_at
      ~cancellation
  =
  Keeper_event_queue_persistence.cancel_pending_accepted_result
    ~base_path
    ~keeper_name:name
    ~applied_at
    ~cancellation
    ~after_commit:(publish_pending ~base_path name)
    ()
;;

(* Every accepted cancellation leaves its receipt in the single-slot
   transition outbox, and the state refuses the next cancellation, transfer or
   turn ack on that queue while the slot is taken. The maintenance projector
   empties it once a minute over a page of owners. The two folds below cancel
   several entries of one queue in one call, so they project each receipt to
   the reaction ledger right after its commit, the way the turn acks already
   do, instead of leaving the second entry to that sweep. Measured 2026-09-14:
   a two-occurrence supersede for one keeper was refused with "cannot cancel
   pending work while an outbox transition exists" on 22 retries in eleven
   minutes, and every one of the keeper's turn acks in between would have been
   refused the same way.

   A fold reads the pending list before it takes the queue lock for each
   entry, so a turn terminal or another cancel can settle an entry first.
   That entry answers [Fold_source_already_left] and the fold goes on to the
   next one instead of failing the whole withdrawal. *)
type fold_cancellation =
  | Fold_cancelled
  | Fold_source_already_left

type fold_cancellation_receipt =
  | Receipt_to_project of Keeper_event_queue_state.transition_receipt
  | Receipt_already_projected
  | Receipt_source_already_left

let commit_and_project_accepted_cancellation ~base_path name ~applied_at cancellation =
  let receipt =
    match
      Keeper_event_queue_persistence.cancel_pending_if_present_result
        ~base_path
        ~keeper_name:name
        ~applied_at
        ~cancellation
        ~after_commit:(publish_pending ~base_path name)
        ()
    with
    | Error detail -> Error detail
    | Ok Keeper_event_queue_persistence.Cancellation_source_withdrawn ->
      Ok Receipt_source_already_left
    | Ok (Keeper_event_queue_persistence.Cancellation_committed (Transition_applied receipt)) ->
      Ok (Receipt_to_project receipt)
    | Ok
        (Keeper_event_queue_persistence.Cancellation_committed
          (Transition_already_applied receipt)) ->
      (* A replay: the receipt is either still waiting in the FIFO outbox (the
         earlier call died between commit and projection) or already projected. *)
      (match
         Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name:name
       with
       | Error detail -> Error detail
       | Ok state ->
         if
           List.exists
             (fun (entry : Keeper_event_queue_state.outbox_entry) ->
                String.equal entry.receipt.transition_id receipt.transition_id)
             (Keeper_event_queue_state.transition_outbox state)
         then Ok (Receipt_to_project receipt)
         else Ok Receipt_already_projected)
    | Ok
        (Keeper_event_queue_persistence.Cancellation_committed
          (Transition_committed_followup_failed { receipt; stage; detail })) ->
      let stage = Keeper_event_queue_persistence.followup_stage_to_string stage in
      Error
        (Printf.sprintf
           "accepted cancellation %s committed but %s follow-up failed: %s"
           receipt.transition_id
           stage
           detail)
  in
  match receipt with
  | Error detail -> Error detail
  | Ok Receipt_source_already_left -> Ok Fold_source_already_left
  | Ok Receipt_already_projected -> Ok Fold_cancelled
  | Ok (Receipt_to_project (receipt : Keeper_event_queue_state.transition_receipt)) ->
    Keeper_reaction_ledger.project_event_queue_transition_outbox_result
      ~base_path
      ~keeper_name:name
      ~expected_transition_id:receipt.transition_id
    |> Result.map (fun () -> Fold_cancelled)
;;

let withdraw_scheduled_rows_result ~of_schedule ~base_path name ~applied_at ~reason =
  (* Cancel propagation (task-370): a cancelled schedule's already-enqueued
     utterances must leave the durable queue at the cancel boundary, not ride
     the wake path of an owner who will never be woken for them again. A cable
     may have queued them: the schedule's own events tell its rows. Each
     removal goes through the exact accepted-cancellation transition, so the
     WAL records it with a distinct operation id and the pending projection
     republishes when the owner lane is live. Reads the durable state through
     persistence directly: a schedule can outlive its keeper's registry
     registration (the purge path cancels exactly such schedules), and the
     queue directory remains the authority for pending stimuli either way.
     An entry a running turn was given is withdrawn like any other; that
     turn's terminal then answers [Turn_selection_withdrawn] instead of
     committing a receipt. *)
  let open Result.Syntax in
  let module P = Keeper_event_queue_persistence in
  match P.delivery_view_result ~base_path ~keeper_name:name ~order:`Queue with
  | Error _ as error -> error
  | Ok view ->
    (* A known dispute must stop this request before any of its other
       occurrences are withdrawn. Each later write still checks the
       selected revision under its own transaction lock. *)
    let* () = match List.find_opt (fun ((s : Keeper_event_queue_state.pending_selection), _) ->
        of_schedule s.source) view.held with
      | Some (_, detail) -> Error detail
      | None -> Ok () in
    let cancelled =
      List.filter_map
        (fun (selection : Keeper_event_queue_state.pending_selection) ->
           if of_schedule selection.source then
             (* One id per cancelled entry, derived from the entry's exact
                address. The wall clock it used to carry has two fractional
                digits, so two entries of one schedule cancelled in the same
                tick collided as an "accepted cancellation operation conflict"
                and the second was never cancelled (2026-09-14, the first tick
                that superseded two pending occurrences at once). The address
                also makes a retry of the same cancellation a replay rather
                than a conflict. *)
             let operation_id =
               Keeper_event_queue_state.schedule_cancel_operation_id
                 ~keeper_name:name
                 ~admitted_revision:selection.admitted_revision
                 selection.source
             in
             Some
               { Keeper_event_queue_state.source = selection.source
               ; source_incarnation = selection.admitted_revision
               ; operator_operation_id = operation_id
               ; reason
               }
           else None)
        view.deliverable
    in
    List.fold_left
      (fun acc cancellation ->
         match acc with
         | Error _ as error -> error
         | Ok count ->
           (match
              commit_and_project_accepted_cancellation
                ~base_path
                name
                ~applied_at
                cancellation
            with
            | Ok Fold_cancelled -> Ok (count + 1)
            | Ok Fold_source_already_left -> Ok count
            | Error detail -> Error detail))
      (Ok 0)
      cancelled
;;

let cancel_scheduled_wakes_result ?except ~base_path name ~applied_at ~schedule_ids ~reason =
  let open Result.Syntax in
  let* of_schedule =
    Keeper_schedule_row.left_by ?except (Workspace.default_config base_path)
      ~covers:(fun ~schedule_instance_id:(_ : string) ~schedule_id ->
        List.exists (String.equal schedule_id) schedule_ids)
  in
  withdraw_scheduled_rows_result ~of_schedule ~base_path name ~applied_at ~reason
;;

let transfer_pending_accepted_result
      ?intake_token
      ~base_path
      name
      ~applied_at
      ~transfer
  =
  let commit () =
    Keeper_event_queue_persistence.transfer_pending_accepted_result
      ~base_path
      ~keeper_name:name
      ~applied_at
      ~transfer
      ~after_commit:(publish_pending ~base_path name)
      ()
    |> Result.map_error (fun detail -> Transfer_pending_storage_error detail)
  in
  match intake_token with
  | Some token ->
    if
      Keeper_shutdown_intake_fence.intake_token_matches
        token
        ~base_path
        ~keeper_name:name
    then commit ()
    else
      Error
        (Transfer_pending_storage_error
           "source transfer durable intake token is not live for this Keeper")
  | None ->
    (match
       Keeper_shutdown_intake_fence.run_durable_intake_if_open
         ~base_path
         ~keeper_name:name
         (fun _intake_token -> commit ())
     with
     | Keeper_shutdown_intake_fence.Intake_committed result -> result
     | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
       Error (Transfer_pending_shutdown_reserved operation_id))
;;

let ack_pending_source_terminal_result
      ~base_path
      name
      ~acked_at
      ~source_terminal
  =
  Keeper_event_queue_persistence.ack_pending_source_terminal_result
    ~base_path
    ~keeper_name:name
    ~acked_at
    ~source_terminal
    ~after_commit:(publish_pending ~base_path name)
    ()
  |> project_source_ack_result ~base_path ~keeper_name:name
;;

let terminalize_pending_turn_completed_result
      ~base_path
      name
      ~applied_at
      ~selection
  =
  Keeper_event_queue_persistence.terminalize_pending_turn_completed_result
    ~base_path
    ~keeper_name:name
    ~applied_at
    ~selection
    ~after_commit:(publish_pending ~base_path name)
    ()
  |> project_turn_terminal_result ~base_path ~keeper_name:name
;;
