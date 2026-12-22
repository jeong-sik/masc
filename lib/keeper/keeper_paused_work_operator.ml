module Queue = Keeper_event_queue
module Queue_state = Keeper_event_queue_state
module Disposition = Keeper_paused_work_disposition_receipt
module Resume = Keeper_paused_work_resume_transaction
module Cancellation = Keeper_paused_work_cancellation_transaction
module Transfer = Keeper_paused_work_transfer_transaction
module Source_terminal = Keeper_paused_work_source_terminal_transaction
module Request = Keeper_paused_work_operator_request

type request = Request.t =
  | Resume_owner of Resume.request
  | Cancel_pending of Cancellation.pending_request
  | Transfer_owner of
      { to_keeper : string
      ; request : Transfer.request
      }
  | Ack_source_terminal of Source_terminal.request

type outcome =
  | Resumed of Resume.success
  | Cancelled of Cancellation.success
  | Transferred of Transfer.success
  | Source_terminal_acked of Source_terminal.success

type error =
  | Invalid_request of string
  | Source_conflict
  | Source_unavailable of string
  | Resume_rejected of Resume.error
  | Cancellation_rejected of Cancellation.error
  | Transfer_rejected of Transfer.error
  | Source_terminal_rejected of Source_terminal.error

type error_class =
  [ `Bad_request
  | `Not_found
  | `Conflict
  | `Unavailable
  ]

type inventory_error =
  | Inventory_meta_read_failed of string
  | Inventory_meta_missing
  | Inventory_queue_read_failed of string

open Result.Syntax
let request_of_yojson = Request.of_yojson

(* An operator echoes the public source, never a credential for a new
   route. Restore only the private fields from the exact queue occurrence
   or the same disposition's durable receipt. The transaction still checks
   that full source under its normal admission and persistence locks. *)
let restore_slack_source config ~keeper_name ~operator_operation_id ~source_incarnation source =
  let base_path = config.Workspace.base_path in
  let read result = Result.map_error (fun detail -> Source_unavailable detail) result in
  let matches (stored : Queue.stimulus) incarnation =
    Int64.equal incarnation source_incarnation
    && String.equal stored.post_id source.Queue.post_id
    && match Queue.stimulus_of_yojson (Keeper_event_queue_public.stimulus stored) with
       | Ok visible -> Keeper_event_queue_time.exact source visible
       | Error _ -> false
  in
  let restore stored incarnation =
    if matches stored incarnation then Ok stored else Error Source_conflict
  in
  let transition receipt =
    let action = receipt.Queue_state.transition in
    restore (Queue_state.transition_source action)
      (Queue_state.transition_source_incarnation action)
  in
  let* receipt = read (Disposition.load config ~keeper_name ~operator_operation_id) in
  match receipt with
  | Some { operation = Disposition.Transfer_owner intent; _ } ->
    restore intent.source intent.source_incarnation
  | Some { operation = Disposition.Ack_source_terminal intent; _ } ->
    restore intent.source intent.source_incarnation
  | Some { operation = Disposition.Resume_owner; _ } -> Error Source_conflict
  | None ->
    let* state = read (Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name) in
    match Queue_state.prior_disposition_by_operation_id operator_operation_id state with
    | Some (Queue_state.Current_receipt receipt) -> transition receipt
    | Some (Queue_state.Projected_witness
              { kind = (Projected_transfer _ | Projected_fusion_terminal
                       | Projected_hitl_terminal | Projected_turn_completed); _ }) ->
      Error Source_conflict
    | Some (Queue_state.Projected_witness ({ kind = Projected_cancel _; _ } as witness)) ->
      (* A cancellation has no separate intent. An older source without
         a private field already matches the witness. Otherwise restore
         the full source from the corresponding projected reaction. *)
      if not (Int64.equal witness.source_incarnation source_incarnation
              && String.equal witness.post_id source.post_id)
      then Error Source_conflict
      else if String.equal witness.source_ref (Queue_state.source_snapshot_ref source)
      then Ok source
      else
        let* projected =
          Eio_guard.run_in_systhread ~label:"paused-cancellation-replay" (fun () ->
            Keeper_reaction_ledger.projected_cancellation ~base_path ~keeper_name
              ~transition_id:witness.transition_id)
          |> Result.map_error (fun error -> Source_unavailable (Dated_jsonl.read_error_to_string error))
        in
        (match projected with
         | Some receipt when Queue_state.transition_receipt_is_projected receipt state ->
           transition receipt
         | Some _ | None -> Error Source_conflict)
    | None ->
      match List.filter (fun (entry : Queue_state.pending_selection) ->
        matches entry.source entry.admitted_revision) (Queue_state.pending_selections state) with
      | [ entry ] -> Ok entry.source
      | [] | _ :: _ :: _ -> Error Source_conflict
;;

let restore_source config ~keeper_name ~operator_operation_id ~source_incarnation source =
  match Queue.continuation_channel_of_payload source.Queue.payload with
  | Some (Keeper_continuation_channel.Slack { registration = Some _; _ }) ->
    Error (Invalid_request "use the public paused-work source")
  | Some (Keeper_continuation_channel.Slack { registration = None; _ }) ->
    restore_slack_source config ~keeper_name ~operator_operation_id ~source_incarnation source
  | None | Some (Keeper_continuation_channel.Dashboard _ | Discord _ | Telegram _
               | Imessage _ | Gate _ | Keeper _ | Unrouted _) -> Ok source
;;

let execute config ~keeper_name = function
  | Resume_owner request ->
    Resume.resume config ~keeper_name request
    |> Result.map (fun success -> Resumed success)
    |> Result.map_error (fun error -> Resume_rejected error)
  | Cancel_pending request ->
    let* source = restore_source config ~keeper_name
        ~operator_operation_id:request.operator_operation_id
        ~source_incarnation:request.source_incarnation request.source in
    Cancellation.cancel_pending config ~keeper_name { request with source }
    |> Result.map (fun success -> Cancelled success)
    |> Result.map_error (fun error -> Cancellation_rejected error)
  | Transfer_owner { to_keeper; request } ->
    let* () =
      if request.continuation_binding = Disposition.continuation_binding_of_source request.source
      then Ok () else Error (Invalid_request "continuation_binding disagrees with the source")
    in
    let* source = restore_source config ~keeper_name
        ~operator_operation_id:request.operator_operation_id
        ~source_incarnation:request.source_incarnation request.source in
    let continuation_binding = Disposition.continuation_binding_of_source source in
    Transfer.transfer_pending config ~from_keeper:keeper_name ~to_keeper
      { request with source; continuation_binding }
    |> Result.map (fun success -> Transferred success)
    |> Result.map_error (fun error -> Transfer_rejected error)
  | Ack_source_terminal request ->
    let* () =
      if Queue_state.source_terminal_receipt_of_stimulus request.source = Ok request.source_receipt
      then Ok () else Error (Invalid_request "source receipt disagrees with the source")
    in
    let* source = restore_source config ~keeper_name
        ~operator_operation_id:request.operator_operation_id
        ~source_incarnation:request.source_incarnation request.source in
    let* source_receipt = Queue_state.source_terminal_receipt_of_stimulus source
      |> Result.map_error (fun detail -> Invalid_request detail) in
    Source_terminal.ack_pending config ~keeper_name { request with source; source_receipt }
    |> Result.map (fun success -> Source_terminal_acked success)
    |> Result.map_error (fun error -> Source_terminal_rejected error)
;;

let commit_status = function
  | `Committed -> "committed"
  | `Already_committed -> "already_committed"
;;

let committed_followup_failed_projection = "committed_followup_failed"

let cancellation_result_json (success : Cancellation.success) =
  let commit_status, ok, projection, receipt, error =
    match success.transition with
    | Keeper_registry_event_queue.Transition_applied receipt ->
      "committed", true, "applied", receipt, None
    | Keeper_registry_event_queue.Transition_already_applied receipt ->
      "already_committed", true, "applied", receipt, None
    | Keeper_registry_event_queue.Transition_committed_followup_failed
        { receipt; stage; detail } ->
      let stage =
        match stage with
        | `Checkpoint -> "checkpoint"
        | `Wal_compaction -> "wal_compaction"
        | `Projection -> "projection"
      in
      ( "committed"
      , false
      , committed_followup_failed_projection
      , receipt
      , Some (Printf.sprintf "%s: %s" stage detail) )
  in
  `Assoc
    ([ "ok", `Bool ok
     ; "committed", `Bool true
     ; "operation", `String "cancel_accepted"
     ; "commit_status", `String commit_status
     ; "projection", `String projection
     ; "receipt", Keeper_event_queue_public.project_at [ "transition"; "source" ]
         (Queue_state.transition_receipt_to_yojson receipt)
     ]
     @ match error with None -> [] | Some detail -> [ "error", `String detail ])
;;

let outcome_to_yojson = function
  | Cancelled success -> cancellation_result_json success
  | Resumed (success : Resume.success) ->
    let commit_status =
      match success.commit_status with
      | Resume.Committed -> commit_status `Committed
      | Resume.Already_committed -> commit_status `Already_committed
    in
    let ok, projection, error =
      match success.projection with
      | Resume.Applied phase ->
        true, Keeper_state_machine.phase_to_string phase, None
      | Resume.Committed_followup_failed failure ->
        ( false
        , committed_followup_failed_projection
        , Some
            (Resume.error_to_string
               { cause = failure; reservation_release = None }) )
    in
    `Assoc
      ([ "ok", `Bool ok
       ; "committed", `Bool true
       ; "operation", `String "resume_owner"
       ; "commit_status", `String commit_status
       ; "projection", `String projection
       ; "receipt", Disposition.public_yojson success.receipt
       ]
       @ match error with None -> [] | Some detail -> [ "error", `String detail ])
  | Transferred (success : Transfer.success) ->
    let commit_status =
      match success.commit_status with
      | Transfer.Committed -> commit_status `Committed
      | Transfer.Already_committed -> commit_status `Already_committed
    in
    let ok, projection, error =
      match success.projection with
      | Transfer.Applied target_projection ->
        let projection =
          match target_projection with
          | Transfer.Enqueued -> "enqueued"
          | Transfer.Already_present -> "already_present"
        in
        true, projection, None
      | Transfer.Committed_followup_failed failure ->
        ( false
        , committed_followup_failed_projection
        , Some
            (Transfer.error_to_string
               { cause = failure; reservation_release = None }) )
    in
    `Assoc
      ([ "ok", `Bool ok
       ; "committed", `Bool true
       ; "operation", `String "transfer_owner"
       ; "commit_status", `String commit_status
       ; "projection", `String projection
       ; "receipt", Disposition.public_yojson success.receipt
       ]
       @ match error with None -> [] | Some detail -> [ "error", `String detail ])
  | Source_terminal_acked (success : Source_terminal.success) ->
    let commit_status =
      match success.commit_status with
      | Source_terminal.Committed -> commit_status `Committed
      | Source_terminal.Already_committed -> commit_status `Already_committed
    in
    let ok, projection, error =
      match success.projection with
      | Source_terminal.Applied _ -> true, "applied", None
      | Source_terminal.Committed_followup_failed failure ->
        ( false
        , committed_followup_failed_projection
        , Some
            (Source_terminal.error_to_string
               { cause = failure; reservation_release = None }) )
    in
    `Assoc
      ([ "ok", `Bool ok
       ; "committed", `Bool true
       ; "operation", `String "ack_source_terminal"
       ; "commit_status", `String commit_status
       ; "projection", `String projection
       ; "receipt", Disposition.public_yojson success.receipt
       ]
       @ match error with None -> [] | Some detail -> [ "error", `String detail ])
;;

let outcome_projection_complete = function
  | Resumed { projection = Resume.Applied _; _ }
  | Cancelled
      { transition =
          ( Keeper_registry_event_queue.Transition_applied _
          | Keeper_registry_event_queue.Transition_already_applied _ )
      ; _
      }
  | Transferred { projection = Transfer.Applied _; _ }
  | Source_terminal_acked { projection = Source_terminal.Applied _; _ } ->
    true
  | Resumed { projection = Resume.Committed_followup_failed _; _ }
  | Cancelled
      { transition = Keeper_registry_event_queue.Transition_committed_followup_failed _; _ }
  | Transferred { projection = Transfer.Committed_followup_failed _; _ }
  | Source_terminal_acked
      { projection = Source_terminal.Committed_followup_failed _; _ } ->
    false
;;

let error_to_string = function
  | Invalid_request detail | Source_unavailable detail -> detail
  | Source_conflict -> "paused-work source no longer matches the selected occurrence"
  | Resume_rejected error -> Resume.error_to_string error
  | Cancellation_rejected error -> Cancellation.error_to_string error
  | Transfer_rejected error -> Transfer.error_to_string error
  | Source_terminal_rejected error -> Source_terminal.error_to_string error
;;

let admission_busy = function
  | Cancellation_rejected (Cancellation.Admission_busy block) -> Some block
  | Transfer_rejected { cause = Transfer.Admission_busy block; _ } -> Some block
  | Source_terminal_rejected
      { cause = Source_terminal.Admission_busy block; _ } ->
    Some block
  | Invalid_request _ | Source_conflict | Source_unavailable _
  | Resume_rejected _
  | Cancellation_rejected
      ( Cancellation.Owner_unavailable _
      | Cancellation.Reservation_conflict _
      | Cancellation.Failed _ )
  | Transfer_rejected
      { cause =
          ( Transfer.Invalid_request _
          | Transfer.Owner_unavailable _
          | Transfer.Reservation_conflict _
          | Transfer.Receipt_lock_failed _
          | Transfer.Receipt_read_failed _
          | Transfer.Receipt_conflict _
          | Transfer.Receipt_write_failed _
          | Transfer.Durable_meta_read_failed _
          | Transfer.Durable_meta_missing _
          | Transfer.Source_owner_not_paused
          | Transfer.Source_owner_identity_changed
          | Transfer.Target_owner_not_active
          | Transfer.Target_owner_identity_changed
          | Transfer.Source_queue_validation_failed _
          | Transfer.Target_queue_validation_failed _
          | Transfer.Source_transfer_shutdown_reserved _
          | Transfer.Target_transfer_shutdown_reserved _
          | Transfer.Committed_projection_failed _ )
      ; _
      }
  | Source_terminal_rejected
      { cause =
          ( Source_terminal.Invalid_request _
          | Source_terminal.Owner_unavailable _
          | Source_terminal.Reservation_conflict _
          | Source_terminal.Receipt_lock_failed _
          | Source_terminal.Receipt_read_failed _
          | Source_terminal.Receipt_conflict _
          | Source_terminal.Receipt_write_failed _
          | Source_terminal.Durable_meta_read_failed _
          | Source_terminal.Durable_meta_missing
          | Source_terminal.Durable_owner_not_paused
          | Source_terminal.Durable_owner_identity_changed
          | Source_terminal.Source_queue_validation_failed _
          | Source_terminal.Committed_ack_failed _ )
      ; _
      } ->
    None
;;

let error_to_yojson error =
  let fields =
    [ "ok", `Bool false; "error", `String (error_to_string error) ]
  in
  match admission_busy error with
  | None -> `Assoc fields
  | Some block ->
    `Assoc
      (fields
       @ [ "error_code", `String "keeper_owner_busy"
         ; "admission", Keeper_owner.autonomous_block_to_yojson block
         ])
;;

let error_class = function
  | Invalid_request _ -> `Bad_request
  | Source_conflict -> `Conflict
  | Source_unavailable _ -> `Unavailable
  | Resume_rejected { cause = Resume.Invalid_request _; _ }
  | Transfer_rejected { cause = Transfer.Invalid_request _; _ }
  | Source_terminal_rejected { cause = Source_terminal.Invalid_request _; _ } ->
    `Bad_request
  | Resume_rejected { cause = Resume.Durable_meta_missing; _ }
  | Cancellation_rejected
      (Cancellation.Failed { cause = Cancellation.Durable_meta_missing; _ })
  | Transfer_rejected { cause = Transfer.Durable_meta_missing _; _ }
  | Source_terminal_rejected { cause = Source_terminal.Durable_meta_missing; _ } ->
    `Not_found
  | Resume_rejected
      { cause =
          ( Resume.Reservation_conflict _
          | Resume.Receipt_conflict _
          | Resume.Operation_conflict
          | Resume.Durable_owner_identity_changed
          | Resume.Durable_owner_not_paused
          | Resume.Registry_owner_identity_changed
          | Resume.Registry_owner_not_paused _ )
      ; _
      }
  | Cancellation_rejected (Cancellation.Reservation_conflict _)
  | Cancellation_rejected
      (Cancellation.Failed
        { cause =
            ( Cancellation.Operation_conflict
            | Cancellation.Durable_owner_not_paused
            | Cancellation.Registry_owner_not_paused _
            )
        ; _
        })
  | Transfer_rejected
      { cause =
          ( Transfer.Reservation_conflict _
          | Transfer.Receipt_conflict _
          | Transfer.Source_owner_not_paused
                  | Transfer.Source_owner_identity_changed
          | Transfer.Target_owner_not_active
                  | Transfer.Target_owner_identity_changed
          | Transfer.Source_queue_validation_failed _
          | Transfer.Target_queue_validation_failed _ )
      ; _
      }
  | Source_terminal_rejected
      { cause =
          ( Source_terminal.Reservation_conflict _
          | Source_terminal.Receipt_conflict _
          | Source_terminal.Durable_owner_not_paused
                  | Source_terminal.Durable_owner_identity_changed
          | Source_terminal.Source_queue_validation_failed _ )
      ; _
      } ->
    `Conflict
  | Resume_rejected
      { cause =
          ( Resume.Receipt_lock_failed _
          | Resume.Receipt_read_failed _
          | Resume.Receipt_write_failed _
          | Resume.Durable_meta_read_failed _
          | Resume.Registry_owner_missing
          | Resume.Projection_failed _ )
      ; _
      }
  | Cancellation_rejected (Cancellation.Admission_busy _)
  | Cancellation_rejected (Cancellation.Owner_unavailable _)
  | Transfer_rejected { cause = Transfer.Admission_busy _; _ }
  | Transfer_rejected { cause = Transfer.Owner_unavailable _; _ }
  | Source_terminal_rejected { cause = Source_terminal.Admission_busy _; _ }
  | Source_terminal_rejected { cause = Source_terminal.Owner_unavailable _; _ }
  | Cancellation_rejected
      (Cancellation.Failed
        { cause =
            ( Cancellation.Durable_meta_read_failed _
            | Cancellation.Queue_replay_failed _
            | Cancellation.Queue_commit_failed _ )
        ; _
        })
  | Transfer_rejected
      { cause =
          ( Transfer.Receipt_lock_failed _
          | Transfer.Receipt_read_failed _
          | Transfer.Receipt_write_failed _
          | Transfer.Durable_meta_read_failed _
          | Transfer.Source_transfer_shutdown_reserved _
          | Transfer.Target_transfer_shutdown_reserved _
          | Transfer.Committed_projection_failed _ )
      ; _
      }
  | Source_terminal_rejected
      { cause =
          ( Source_terminal.Receipt_lock_failed _
          | Source_terminal.Receipt_read_failed _
          | Source_terminal.Receipt_write_failed _
          | Source_terminal.Durable_meta_read_failed _
          | Source_terminal.Committed_ack_failed _ )
      ; _
      } ->
    `Unavailable
;;

let pending_item_to_yojson
      (selection : Queue_state.pending_selection)
  =
  let source = selection.source in
  let source_terminal_receipt_kind =
    match Queue_state.source_terminal_receipt_of_stimulus source with
    | Ok receipt -> `String (Disposition.source_terminal_receipt_kind receipt)
    | Error _ -> `Null
  in
  `Assoc
    [ "source", Keeper_event_queue_public.stimulus source
    ; "source_incarnation", `Intlit (Int64.to_string selection.admitted_revision)
    ; ( "continuation_binding"
      , Disposition.continuation_binding_of_source source
        |> Disposition.continuation_binding_to_yojson
        |> Keeper_continuation_channel.public_yojson_at [ "channel" ] )
    ; "source_terminal_receipt_kind", source_terminal_receipt_kind
    ]
;;

let inventory_json config ~keeper_name =
  let* meta =
    Keeper_meta_store.read_meta config keeper_name
    |> Result.map_error (fun detail -> Inventory_meta_read_failed detail)
  in
  let* meta =
    match meta with
    | Some meta -> Ok meta
    | None -> Error Inventory_meta_missing
  in
  let* state =
    Keeper_event_queue_persistence.load_state_result
      ~base_path:config.Workspace.base_path
      ~keeper_name
    |> Result.map_error (fun detail -> Inventory_queue_read_failed detail)
  in
  let pending = Queue_state.pending_selections state in
  let pause_kind = Keeper_activation_readiness.pause_kind meta in
  Ok
    (`Assoc
      [ "schema", `String "masc.keeper.paused-work.inventory.v2"
      ; "operator_request_schema", `String Request.schema
      ; "keeper_name", `String keeper_name
      ; ( "owner"
        , `Assoc
            [ "trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
            ; "paused", `Bool meta.paused
            ; ( "pause_kind"
              , `String (Keeper_activation_readiness.pause_kind_to_wire pause_kind) )
            ] )
      ; ( "queue"
        , `Assoc
            [ "revision", `Intlit (Int64.to_string (Queue_state.revision state))
            ; "pending_count", `Int (List.length pending)
            ; "pending", `List (List.map pending_item_to_yojson pending)
            ; ( "transition_outbox_count"
              , `Int (List.length (Queue_state.transition_outbox state)) )
            ; ( "accepted_transfer_projection_count"
              , `Int
                  (List.length (Queue_state.accepted_transfer_projections state)) )
            ] )
      ])
;;

let inventory_error_to_string = function
  | Inventory_meta_read_failed detail -> "keeper metadata read failed: " ^ detail
  | Inventory_meta_missing -> "keeper metadata is missing"
  | Inventory_queue_read_failed detail -> "keeper event queue read failed: " ^ detail
;;
