type continuation_binding =
  | Routed of Keeper_continuation_channel.t
  | No_channel

type transfer_owner =
  { from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  ; source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; continuation_binding : continuation_binding
  }

type source_terminal_operation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; source_receipt : Keeper_event_queue_state.source_terminal_receipt
  }

type operation =
  | Resume_owner
  | Transfer_owner of transfer_owner
  | Ack_source_terminal of source_terminal_operation

type keeper_lock = { keeper_name : string; directory : string }

type t =
  { keeper_name : string
  ; expected_trace_id : Keeper_id.Trace_id.t
  ; operator_operation_id : string
  ; requested_at : float
  ; operation : operation
  }

type save_result =
  | Created
  | Existing of t
  | Queue_conflict

open Result.Syntax
(* The receipt shape and the store that holds it move together. [of_yojson] is
   an exhaustive match over the sorted field list, so a field removed from the
   shape makes every stored receipt unreadable, and [save_if_absent] reads
   before it writes — the operation id then neither replays its receipt nor
   records a new one. #29590 removed [expected_generation] without moving
   either name and wedged 97 of 98 live receipts that way.

   The folder's name is in [Masc_entry], so a bump changes both. The tests that
   build a receipt's path from [store_version] fail when only one moved.
   Nothing forces the bump itself: a fixture pin was tried here and
   removed, because removing a field and deleting the matching fixture line
   passes it with the version unmoved, and because CI on this repo has started
   after the merge it was meant to gate (#27715). What catches a shape change
   today is the behavioural suite around it, which builds real receipts. *)
let store_version = "v9"
let schema = "masc.keeper.paused-work-disposition." ^ store_version
let store_dirname = Masc_entry.(name Paused_work_dispositions)

let source_of_operation = function
  | Resume_owner -> None
  | Ack_source_terminal a -> Some a.source
  | Transfer_owner t -> Some t.source
;;

let equal left right =
  String.equal left.keeper_name right.keeper_name
  && Keeper_id.Trace_id.equal left.expected_trace_id right.expected_trace_id
  && String.equal left.operator_operation_id right.operator_operation_id
  && Keeper_event_queue_time.same_clock left.requested_at right.requested_at
  && left.operation = right.operation
  && Option.equal Keeper_event_queue_time.exact
       (source_of_operation left.operation) (source_of_operation right.operation)
;;

let continuation_binding_of_source source =
  match source.Keeper_event_queue.payload with
  | Keeper_event_queue.Connector_attention attention -> Routed attention.channel
  | Keeper_event_queue.Hitl_resolved resolution -> Routed resolution.channel
  (* The conversation the question was asked in, so a paused keeper's answer
     goes back where the human is waiting. *)
  | Keeper_event_queue.Ask_answered answered -> Routed answered.channel
  | Keeper_event_queue.Fork_completed c -> Routed c.fk_channel
  | Keeper_event_queue.Check_run_finished finish -> Routed finish.cr_channel
  (* The conversation that asked for the run whose result this is. *)
  | Keeper_event_queue.Tool_result_ready ready -> Routed ready.tr_channel
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Schedule_due _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_outcome _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  (* The answer arriving is the reply; it names no further destination. *)
  | Keeper_event_queue.Delegate_completed _
  (* The cable names a Keeper, not a conversation. *)
  | Keeper_event_queue.Patchbay_event _ ->
    No_channel
;;

let validate receipt =
  if String.equal (String.trim receipt.keeper_name) ""
  then Error "paused-work disposition keeper name must not be empty"
  else if String.equal (String.trim receipt.operator_operation_id) ""
  then Error "paused-work disposition operation ID must not be empty"
  else if not (Float.is_finite receipt.requested_at)
  then Error "paused-work disposition request time must be finite"
  else if not (Option.fold ~none:true ~some:Keeper_event_queue_time.finite
                 (source_of_operation receipt.operation))
  then Error "paused-work disposition source timestamps must be finite"
  else
    match receipt.operation with
    | Resume_owner -> Ok ()
    | Transfer_owner transfer ->
      if Option.is_some (Keeper_event_queue.fork_completion transfer.source)
      then Error "a private fork cannot be transferred"
      else if not (String.equal transfer.from_keeper receipt.keeper_name)
      then Error "paused-work transfer source Keeper does not match receipt owner"
      else if String.equal (String.trim transfer.to_keeper) ""
      then Error "paused-work transfer target Keeper must not be empty"
      else if String.equal transfer.from_keeper transfer.to_keeper
      then Error "paused-work transfer source and target Keepers must differ"
      else if Int64.compare transfer.source_incarnation 0L < 0
      then Error "paused-work transfer source incarnation must not be negative"
      else if String.equal (String.trim transfer.source.post_id) ""
      then Error "paused-work transfer source post id must not be empty"
      else if
        transfer.continuation_binding
        <> continuation_binding_of_source transfer.source
      then Error "paused-work transfer continuation binding does not match source"
      else Ok ()
    | Ack_source_terminal operation ->
      if Int64.compare operation.source_incarnation 0L < 0
      then Error "paused-work source-terminal incarnation must not be negative"
      else
        let* exact =
          Keeper_event_queue_state.source_terminal_receipt_of_stimulus
            operation.source
        in
        if exact = operation.source_receipt
        then Ok ()
        else Error "paused-work source-terminal receipt does not match source"
;;

let keeper_dir config keeper_name =
  let root = Filename.concat (Workspace.masc_dir config) store_dirname in
  Keeper_queue_receipt_store.paused_directory ~root ~keeper_name
;;

let receipt_path config ~keeper_name ~operator_operation_id =
  Keeper_queue_receipt_store.paused_path
    ~directory:(keeper_dir config keeper_name) ~operator_operation_id
;;

let continuation_binding_to_yojson = function
  | Routed channel ->
    `Assoc
      [ "kind", `String "routed"
      ; "channel", Keeper_continuation_channel.to_yojson channel
      ]
  | No_channel -> `Assoc [ "kind", `String "no_channel" ]
;;

let transfer_owner_to_yojson transfer =
  `Assoc
    [ "from_keeper", `String transfer.from_keeper
    ; "to_keeper", `String transfer.to_keeper
    ; "target_trace_id", `String (Keeper_id.Trace_id.to_string transfer.target_trace_id)
    ; "source", Keeper_event_queue.stimulus_to_yojson transfer.source
    ; "source_incarnation", `Intlit (Int64.to_string transfer.source_incarnation)
    ; "continuation_binding", continuation_binding_to_yojson transfer.continuation_binding
    ]
;;

let source_terminal_receipt_kind = function
  | Keeper_event_queue_state.Hitl_terminal _ -> "hitl_terminal"
  | Keeper_event_queue_state.Turn_completed -> "turn_completed"
;;

let source_terminal_operation_to_yojson operation =
  `Assoc
    [ "source", Keeper_event_queue.stimulus_to_yojson operation.source
    ; "source_incarnation", `Intlit (Int64.to_string operation.source_incarnation)
    ; "source_receipt_kind", `String (source_terminal_receipt_kind operation.source_receipt)
    ]
;;

let to_yojson receipt =
  let common operation extra =
    `Assoc
      ([ "schema", `String schema
       ; "operation", `String operation
       ; "keeper_name", `String receipt.keeper_name
       ; ( "expected_trace_id"
         , `String (Keeper_id.Trace_id.to_string receipt.expected_trace_id) )
       ; "operator_operation_id", `String receipt.operator_operation_id
       ; "requested_at", `Float receipt.requested_at
       ]
       @ extra)
  in
  match receipt.operation with
  | Resume_owner -> common "resume_owner" []
  | Transfer_owner transfer ->
    common
      "transfer_owner"
      [ "transfer", transfer_owner_to_yojson transfer ]
  | Ack_source_terminal operation ->
    common
      "ack_source_terminal"
      [ "source_terminal", source_terminal_operation_to_yojson operation ]
;;

let sorted fields =
  List.sort (fun (left, _) (right, _) -> String.compare left right) fields
;;

let requested_at_of_yojson = function
  | `Float value -> Ok value
  | `Int value -> Ok (Float.of_int value)
  | `Intlit value ->
    (match Float.of_string_opt value with
     | Some value -> Ok value
     | None -> Error "paused-work disposition request time is invalid")
  | _ -> Error "paused-work disposition request time must be numeric"
;;

let source_incarnation_of_yojson = function
  | `Int value -> Ok (Int64.of_int value)
  | `Intlit value ->
    (match Int64.of_string_opt value with
     | Some value -> Ok value
     | None -> Error "paused-work disposition source incarnation is invalid")
  | _ -> Error "paused-work disposition source incarnation must be an integer"
;;

let continuation_binding_of_yojson = function
  | `Assoc fields ->
    (match sorted fields with
     | [ "kind", `String "no_channel" ] -> Ok No_channel
     | [ "channel", channel_json; "kind", `String "routed" ] ->
       let* channel = Keeper_continuation_channel.of_yojson channel_json in
       Ok (Routed channel)
     | _ -> Error "paused-work transfer continuation binding fields are not exact")
  | _ -> Error "paused-work transfer continuation binding must be an object"
;;

let transfer_owner_of_yojson = function
  | `Assoc fields ->
    (match sorted fields with
     | [ ("continuation_binding", continuation_binding_json)
       ; ("from_keeper", `String from_keeper)
       ; ("source", source_json)
       ; ("source_incarnation", source_incarnation_json)
       ; ("target_trace_id", `String target_trace_id)
       ; ("to_keeper", `String to_keeper)
       ] ->
       let* target_trace_id = Keeper_id.Trace_id.of_string target_trace_id in
       let* source = Keeper_event_queue.stimulus_of_yojson source_json in
       let* source_incarnation = source_incarnation_of_yojson source_incarnation_json in
       let* continuation_binding =
         continuation_binding_of_yojson continuation_binding_json
       in
       Ok
         { from_keeper
         ; to_keeper
         ; target_trace_id
         ; source
         ; source_incarnation
         ; continuation_binding
         }
     | _ -> Error "paused-work transfer fields are not exact")
  | _ -> Error "paused-work transfer must be an object"
;;

let source_terminal_operation_of_yojson = function
  | `Assoc fields ->
    (match sorted fields with
     | [ ("source", source_json)
       ; ("source_incarnation", source_incarnation_json)
       ; ("source_receipt_kind", `String source_receipt_kind)
       ] ->
       let* source = Keeper_event_queue.stimulus_of_yojson source_json in
       let* source_incarnation = source_incarnation_of_yojson source_incarnation_json in
       let* source_receipt =
         Keeper_event_queue_state.source_terminal_receipt_of_stimulus source
       in
       let* () =
         if String.equal source_receipt_kind (source_terminal_receipt_kind source_receipt)
         then Ok ()
         else Error "paused-work source-terminal receipt kind does not match source"
       in
       Ok { source; source_incarnation; source_receipt }
     | _ -> Error "paused-work source-terminal fields are not exact")
  | _ -> Error "paused-work source-terminal operation must be an object"
;;

let receipt_of_common
      ~keeper_name
      ~expected_trace_id
      ~operator_operation_id
      ~requested_at_json
      ~operation
  =
  let* requested_at = requested_at_of_yojson requested_at_json in
  let* expected_trace_id = Keeper_id.Trace_id.of_string expected_trace_id in
  let receipt =
    { keeper_name
    ; expected_trace_id
    ; operator_operation_id
    ; requested_at
    ; operation
    }
  in
  let* () = validate receipt in
  if Keeper_event_queue_operation_id.is_operator ~keeper_name operator_operation_id
  then Ok receipt
  else Error "automatic operation cannot own a paused disposition"
;;

let of_yojson = function
  | `Assoc fields ->
    (match sorted fields with
     | [ ("expected_trace_id", `String expected_trace_id)
       ; ("keeper_name", `String keeper_name)
       ; ("operation", `String "resume_owner")
       ; ("operator_operation_id", `String operator_operation_id)
       ; ("requested_at", requested_at_json)
       ; ("schema", `String receipt_schema)
       ] ->
       if not (String.equal receipt_schema schema)
       then Error "unsupported paused-work disposition receipt schema"
       else
         receipt_of_common
           ~keeper_name
           ~expected_trace_id
           ~operator_operation_id
           ~requested_at_json
           ~operation:Resume_owner
     | [ ("expected_trace_id", `String expected_trace_id)
       ; ("keeper_name", `String keeper_name)
       ; ("operation", `String "transfer_owner")
       ; ("operator_operation_id", `String operator_operation_id)
       ; ("requested_at", requested_at_json)
       ; ("schema", `String receipt_schema)
       ; ("transfer", transfer_json)
       ] ->
       if not (String.equal receipt_schema schema)
       then Error "unsupported paused-work disposition receipt schema"
       else
         let* transfer = transfer_owner_of_yojson transfer_json in
         receipt_of_common
           ~keeper_name
           ~expected_trace_id
           ~operator_operation_id
           ~requested_at_json
           ~operation:(Transfer_owner transfer)
     | [ ("expected_trace_id", `String expected_trace_id)
       ; ("keeper_name", `String keeper_name)
       ; ("operation", `String "ack_source_terminal")
       ; ("operator_operation_id", `String operator_operation_id)
       ; ("requested_at", requested_at_json)
       ; ("schema", `String receipt_schema)
       ; ("source_terminal", source_terminal_json)
       ] ->
       if not (String.equal receipt_schema schema)
       then Error "unsupported paused-work disposition receipt schema"
       else
         let* operation =
           source_terminal_operation_of_yojson source_terminal_json
         in
         receipt_of_common
           ~keeper_name
           ~expected_trace_id
           ~operator_operation_id
           ~requested_at_json
           ~operation:(Ack_source_terminal operation)
     | _ -> Error "paused-work disposition receipt fields are not exact")
  | _ -> Error "paused-work disposition receipt must be a JSON object"
;;

let load config ~keeper_name ~operator_operation_id =
  if String.equal (String.trim keeper_name) ""
  then Error "paused-work disposition keeper name must not be empty"
  else if String.equal (String.trim operator_operation_id) ""
  then Error "paused-work disposition operation ID must not be empty"
  else
    let path = receipt_path config ~keeper_name ~operator_operation_id in
    let* stored =
      Fs_compat.load_owned_regular_file ~ownership_root:(Workspace.masc_dir config) path
      |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
    match stored with
    | None -> Ok None
    | Some bytes ->
      (* Intake can already be held while a recovery worker waits for
         it. A large receipt cannot require that same shared worker. *)
      let* json = Eio_guard.run_in_systhread ~label:"paused-receipt-read" (fun () ->
          Safe_ops.parse_json_safe ~context:path bytes) in
      let* receipt = of_yojson json in
      if
        String.equal receipt.keeper_name keeper_name
        && String.equal receipt.operator_operation_id operator_operation_id
      then Ok (Some receipt)
      else Error "paused-work disposition receipt path identity does not match payload"
;;

let prepare_lock config ~keeper_name =
  if String.equal (String.trim keeper_name) ""
  then Error "paused-work disposition keeper name must not be empty"
  else
    let dir = keeper_dir config keeper_name in
    let prepared =
      try
        (* fire-and-forget: only [ensure_dir]'s side effect matters; a failure is caught below and surfaced as [Error]. *)
        ignore (Keeper_fs.ensure_dir dir : string);
        Ok ()
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Error (Printexc.to_string exn)
    in
    let* () = prepared in
    Ok ({ keeper_name; directory = dir } : keeper_lock)
;;

let with_keeper_lock config ~keeper_name f =
  let* lock = prepare_lock config ~keeper_name in
  File_lock_eio.with_durable_lock
    ~lock_path:(Filename.concat lock.directory "keeper-disposition.lock")
    (fun () -> f lock)
  |> Result.map_error File_lock_eio.durable_lock_error_to_string
;;

let load_confirmed (lock : keeper_lock) config ~operator_operation_id =
  let keeper_name = lock.keeper_name in
  if not (String.equal lock.directory (keeper_dir config keeper_name))
  then Error "paused-work disposition lock belongs to a different workspace"
  else
    let* stored = load config ~keeper_name ~operator_operation_id in
    match stored with
    | None -> Ok None
    | Some _ ->
      (* A failed directory sync after rename leaves readable bytes.
         Neither queue checkpoint syncs this separate receipt directory. *)
      let path = receipt_path config ~keeper_name ~operator_operation_id in
      let* () = Fs_compat.sync_file_and_parent_strict path in
      Ok stored
;;

let confirm_if_present config ~keeper_name ~operator_operation_id =
  (* A generic queue transfer has no paused-work receipt. Do not create
     its directory on a read. Once observed, re-read under its writer lock. *)
  let* observed = load config ~keeper_name ~operator_operation_id in
  match observed with
  | None -> Ok None
  | Some prior ->
    (* A recovery worker must not wait behind a disposition that itself
       needs the shared executor. Leave the outbox for the next pass. *)
    let directory = keeper_dir config keeper_name in
    let lock_path = Filename.concat directory "keeper-disposition.lock" in
    let verify () =
      let* current = load_confirmed {keeper_name; directory} config ~operator_operation_id in
      match current with
      | Some receipt when equal receipt prior -> Ok current
      | Some _ | None -> Error "paused-work receipt changed before confirmation"
    in
    match File_lock_eio.try_with_durable_lock_observed ~lock_path verify with
    | Lock_held_elsewhere -> Error "paused-work receipt writer is active"
    | Lock_attempted (Lock_not_acquired error)
    | Lock_attempted (Body_completed {release_error = Some error; _}) ->
      Error (File_lock_eio.durable_lock_error_to_string error)
    | Lock_attempted (Body_completed {value; release_error = None}) -> value
;;

(* A resume or a terminal acknowledgement can hold the id of an ordinary
   transfer that an older version committed. Such a receipt started no
   transfer, so it says nothing about that one. *)
let confirmed_transfer config ~from_keeper ~operator_operation_id =
  let* stored = confirm_if_present config ~keeper_name:from_keeper ~operator_operation_id in
  match stored with
  | None | Some { operation = Resume_owner | Ack_source_terminal _; _ } -> Ok None
  | Some { operation = Transfer_owner asked; requested_at; _ } ->
    let transfer : Keeper_event_queue_state.accepted_transfer =
      { source = asked.source
      ; source_incarnation = asked.source_incarnation
      ; operator_operation_id
      ; from_keeper = asked.from_keeper
      ; to_keeper = asked.to_keeper
      ; target_trace_id = asked.target_trace_id
      }
    in
    Ok (Some (transfer, requested_at))
;;

let check_committed_transfer config ~applied_at
      (transfer : Keeper_event_queue_state.accepted_transfer) =
  let* stored =
    confirmed_transfer config ~from_keeper:transfer.from_keeper
      ~operator_operation_id:transfer.operator_operation_id
  in
  match stored with
  | None -> Ok ()
  | Some (asked, requested_at)
    when asked = transfer
         && Keeper_event_queue_time.exact asked.source transfer.source
         && Keeper_event_queue_time.same_clock requested_at applied_at -> Ok ()
  | Some _ -> Error "paused-work receipt conflicts with the source transfer"
;;

let available ~keeper_name ~operator_operation_id state =
  Keeper_event_queue_operation_id.available ~keeper_name ~operator_operation_id
    ~evicted_transition_ids:(Keeper_event_queue_state.evicted_transition_ids state)
;;

let with_queue_operation config ~keeper_name ~operator_operation_id ~state commit =
  let* lock = prepare_lock config ~keeper_name in
  let lock_path = Filename.concat lock.directory "keeper-disposition.lock" in
  let occupied () =
    if not (available ~keeper_name ~operator_operation_id state) then Ok true
    else
      let* prior = load config ~keeper_name ~operator_operation_id in
      Ok (Option.is_some prior)
  in
  (* Intake and the schedule ledger can already be held. Never wait for
     a paused writer, or release the lock between absence and the ACK. *)
  let run () = Keeper_event_queue_transition_laws.Claim.claim occupied commit in
  match File_lock_eio.try_with_durable_lock_observed ~lock_path run with
  | Lock_held_elsewhere -> Error "paused-work receipt writer is active"
  | Lock_attempted (Lock_not_acquired error) ->
    Error (File_lock_eio.durable_lock_error_to_string error)
  | Lock_attempted (Body_completed {value; release_error}) ->
    (* The queue result determines whether an ACK exists. A later cleanup
       error must not turn a committed ACK into a fresh rejection. *)
    Option.iter (fun error ->
      Log.Keeper.error "operator receipt lock cleanup failed keeper=%s error=%s"
        keeper_name (File_lock_eio.durable_lock_error_to_string error)) release_error;
    value
;;

let queue_occupied config (receipt : t) =
  let module P = Keeper_event_queue_persistence in
  let module S = Keeper_event_queue_state in
  let keeper_name = receipt.keeper_name and operator_operation_id = receipt.operator_operation_id in
  let* state =
    match P.validate_existing_state_read_only_classified_result
            ~base_path:config.Workspace.base_path ~keeper_name with
    | Error (State_failed (State_missing _)) -> Ok S.empty
    | Error ((Owner_unresolved _ | Read_raised _ | State_failed (File_rejected _)) as failure) ->
      Error (P.read_only_failure_to_string failure)
    | Ok state -> Ok state
  in
  Ok (not (available ~keeper_name ~operator_operation_id state)
      || Option.is_some (S.prior_disposition_by_operation_id operator_operation_id state))
;;

let save_new config (receipt : t) =
  let root = Workspace.masc_dir config in
  let path =
    receipt_path
      config
      ~keeper_name:receipt.keeper_name
      ~operator_operation_id:receipt.operator_operation_id
  in
  let* bytes =
    Eio_guard.run_in_systhread ~label:"paused-receipt-write" (fun () ->
      try Ok (Yojson.Safe.to_string (to_yojson receipt)) with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Error (Printexc.to_string exn)) in
  (match Keeper_fs.save_bytes_durable_atomic ~ownership_root:root path bytes with
   | Error error -> Error (Keeper_fs.durable_write_error_to_string error)
   | Ok () ->
     let* persisted =
       load
         config
         ~keeper_name:receipt.keeper_name
         ~operator_operation_id:receipt.operator_operation_id
     in
     (match persisted with
      | Some persisted when equal persisted receipt -> Ok Created
      | Some _ -> Error "paused-work disposition receipt changed after durable write"
      | None -> Error "paused-work disposition receipt missing after durable write"))
;;

let save_if_absent (lock : keeper_lock) config receipt =
  let* () = validate receipt in
  let* () =
    if String.equal lock.keeper_name receipt.keeper_name
    then Ok ()
    else Error "paused-work disposition lock owner does not match receipt"
  in
  if not (Keeper_event_queue_operation_id.is_operator
            ~keeper_name:receipt.keeper_name receipt.operator_operation_id)
  then Ok Queue_conflict
  else
    let* existing =
      load_confirmed lock config ~operator_operation_id:receipt.operator_operation_id
    in
    match existing with
    | Some existing -> Ok (Existing existing)
    | None ->
      let* stored =
        Keeper_event_queue_transition_laws.Claim.claim
          (fun () -> queue_occupied config receipt)
          (fun () -> save_new config receipt)
      in
      (match stored with
       | None -> Ok Queue_conflict
       | Some result -> Ok result)
;;
