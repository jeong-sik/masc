module Outbox = Keeper_client_tool_outbox

let tool_name = "tool_execute"

(* The outbox format keeps a vendor session id in [thread_id] and a vendor turn
   id in [turn_id]. A background run has neither, so the first names the
   producer and the second repeats the request id. [call_id] is the request id
   the start result gave the model. *)
let producer_label = "execute_background"

(* Key of the producer context kept in the request record. *)
let context_key = Keeper_msg_async_record.background_context_key

let arguments_field = "arguments"

(* The channel of the turn that started the run, kept in the request record so
   a receipt written after a restart names it too. *)
let origin_field = Keeper_msg_async_record.background_origin_field

let keeper_id_field = "keeper_id"

(* The turn that started the run. Its result can come after a history clear,
   and by this the session record knows whose words came back with it. *)
let turn_field = "turn_ref"

type request =
  { keeper_id : Keeper_id.Uid.t
  ; arguments : Yojson.Safe.t
  ; origin : Keeper_continuation_channel.t
  ; made_in : Ids.Turn_ref.t option
  }

let request_context { keeper_id; arguments; origin; made_in } =
  [ ( context_key
    , `Assoc
        ([ keeper_id_field, Keeper_id.uid_to_yojson keeper_id
         ; arguments_field, arguments
         ; origin_field, Keeper_continuation_channel.to_yojson origin
         ]
         @ match made_in with
           | Some turn_ref -> [ turn_field, Ids.Turn_ref.to_yojson turn_ref ]
           | None -> []) )
  ]
;;

let belongs_to (meta : Keeper_meta_contract.keeper_meta) request =
  Option.exists (Keeper_id.Uid.equal request.keeper_id) meta.keeper_id
;;

let origin_of_call = function
  | Some channel -> channel
  | None ->
    Keeper_continuation_channel.unrouted
      "the turn that started this background run had no originating channel"
;;

type ending =
  | Finished of Keeper_tool_execution.t
  | Unfinished of { cause : string }

(* What every unfinished receipt says about the command itself. *)
let effect_unknown =
  "The command may not have started, may have run to its end, or may have \
   stopped partway. Inspect the state it changes before running it again."

let restart_cause =
  "The server restarted before this run was recorded as finished. " ^ effect_unknown
;;

let cancelled_cause = function
  | Keeper_msg_async.Operator_request ->
    "An operator cancelled the run before its exit status was recorded. "
    ^ effect_unknown
  | Keeper_msg_async.Runtime_cancellation ->
    "The server runtime cancelled the run before its exit status was recorded. "
    ^ effect_unknown
;;

let raised_cause ~detail =
  Printf.sprintf
    "Execute raised before it returned a result (%s). Its exit status was not \
     recorded. %s"
    detail
    effect_unknown
;;

let response_json ~request_id = function
  | Finished (execution : Keeper_tool_execution.t) ->
    `Assoc
      [ "request_id", `String request_id
      ; ( "outcome"
        , `String
            (Tool_result.string_of_disposition execution.Keeper_tool_execution.disposition) )
      ; ( "result"
        , match execution.Keeper_tool_execution.data with
          | Some data -> data
          | None -> `String execution.Keeper_tool_execution.raw_output )
      ]
  | Unfinished { cause } ->
    `Assoc
      [ "request_id", `String request_id
      ; "outcome", `String "unfinished"
      ; "result", `Assoc [ "ok", `Bool false; "message", `String cause ]
      ]
;;

let receipt ~request_id ~arguments ending : Outbox.receipt =
  { thread_id = producer_label
  ; turn_id = request_id
  ; call_id = request_id
  ; tool_name
  ; arguments
  ; response = response_json ~request_id ending
  }
;;

(* The start result of a background Execute: [status] is an object with a
   [kind], and [typed] and the call time are present as in a finished payload.
   [kind] is [started] where a finished call has [exit]. How the result
   arrives later is said once, in the Execute tool description
   (config/tools/tool_execute.toml), and is not repeated in every start
   result. *)
let started_json ~request_id ~elapsed_ms =
  `Assoc
    [ "ok", `Bool true
    ; "status", `Assoc [ "kind", `String "started" ]
    ; "request_id", `String request_id
    ; "typed", `Bool true
    ; Keeper_tool_execute_runtime.execution_time_field, `Int elapsed_ms
    ]
;;

(* The Keeper holds a receipt for the run when the end of the command was
   written before the request was settled. An [unfinished] receipt after that
   would tell the model the command ended and also that it may not have
   started. An execution that owns the receipt still holds it, so the read
   sees every receipt. *)
let holds_receipt ~base_path ~keeper_name ~request_id =
  Result.map
    (fun snapshot -> Outbox.contains_call snapshot ~call_id:request_id)
    (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt)
;;

(* The durable identity survives an ordinary stop and a new conversation.
   Metadata deletion and creation take the same per-Keeper lifecycle lock
   as the check and write below. A read here must never create the Keeper. *)
let read_recipient ~base_path ~keeper_name =
  let path =
    Filename.concat
      (Common.keepers_runtime_dir_of_base ~base_path)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Metadata)
  in
  match Keeper_meta_store.read_meta_file_path_read_only ~ownership_root:base_path path with
  | Ok None -> Ok None
  | Ok (Some meta) when String.equal meta.name keeper_name -> Ok (Some meta)
  | Ok (Some _) -> Error "the stored Keeper name does not match the receipt recipient"
  | Error (Unreadable detail | Invalid_json detail | Not_current detail) ->
    Error ("cannot verify the background run's Keeper: " ^ detail)
;;

(* The run's receipt carries the arguments its turn wrote, so their writers go
   on the session record with it. *)
let retain_run ~base_path ~(meta : Keeper_meta_contract.keeper_meta) ~request_id ~request ending =
  let keeper_name = meta.name in
  Keeper_session_record.enter_late
    (Keeper_session_record.place ~base_path ~keeper_name)
    (Keeper_session_record.Result_of_call
       { made_in = request.made_in; trace_id = meta.runtime.trace_id })
    ~store:(fun () ->
      Outbox.retain ~base_path ~keeper_name ~origin:request.origin
        (receipt ~request_id ~arguments:(Outbox.Known request.arguments) ending))
;;

let retain ~base_path ~keeper_name ~request_id ~request ending =
  let open Result.Syntax in
  Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
    let* current = read_recipient ~base_path ~keeper_name in
    match current with
    | None -> Ok `Retired
    | Some meta when not (belongs_to meta request) -> Ok `Retired
    | Some meta ->
      let* held =
        match ending with
        | Finished _ -> Ok false
        | Unfinished _ -> holds_receipt ~base_path ~keeper_name ~request_id
      in
      if held then Ok `Held
      else
        let* () = retain_run ~base_path ~meta ~request_id ~request ending in
        Ok `Stored)
;;

(* Release the lifecycle lock before notifying the Owner. The maintenance
   pulse finds a retained receipt when the wake cannot be committed. *)
let deliver ~base_path ~keeper_name ~request_id ~request ending =
  match retain ~base_path ~keeper_name ~request_id ~request ending with
  | Error detail -> Error detail
  | Ok `Held -> Ok ()
  | Ok `Retired ->
    Log.Keeper.routine ~keeper_name
      "execute background %s: original Keeper no longer present" request_id;
    Ok ()
  | Ok `Stored ->
    (match Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name with
     | Ok () -> ()
     | Error (Keeper_client_tool_outbox_wake.Intake_shutdown_reserved operation_id) ->
       Log.Keeper.routine
         ~keeper_name
         "execute background %s: wake held by shutdown operation=%s"
         request_id
         (Keeper_shutdown_types.Operation_id.to_string operation_id)
     | Error (Keeper_client_tool_outbox_wake.Notify_failed detail) ->
       Log.Keeper.warn
         ~keeper_name
         "execute background %s: wake deferred: %s"
         request_id
         detail
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       Log.Keeper.warn
         ~keeper_name
         "execute background %s: wake raised: %s"
         request_id
         (Printexc.to_string exn));
    Ok ()
;;

(* What [Keeper_msg_async] keeps as the request's own result, for a poller. The
   receipt is the model's copy. *)
let async_result ~start_time (execution : Keeper_tool_execution.t) =
  match execution.Keeper_tool_execution.disposition with
  | Tool_result.Completed () | Tool_result.Deferred () ->
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ?data:execution.Keeper_tool_execution.data
      ()
  | Tool_result.Failed class_ ->
    Tool_result.make_err
      ~tool_name
      ~class_
      ~start_time
      ?data:execution.Keeper_tool_execution.data
      ~effect_disposition:execution.Keeper_tool_execution.failure_effect_disposition
      execution.Keeper_tool_execution.raw_output
;;

let record_unfinished ~base_path ~keeper_name ~request ~request_id ~cause =
  match deliver ~base_path ~keeper_name ~request_id ~request (Unfinished { cause }) with
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.warn
      ~keeper_name
      "execute background %s: receipt not written: %s"
      request_id
      detail
;;

(* A cancellation that cuts the worker while the command runs is not caught
   here. [Keeper_msg_async] calls the abort callback of [defer] for it, before
   it records the request as cancelled, and that callback writes the receipt.
   The two writes below happen after the command's end is known, so each is
   protected: a cancellation that arrives during them must not drop the
   receipt. *)
let worker ~config ~meta ~request ~run ~request_id request_sw =
  let start_time = Tool_timing.start () in
  let keeper_name = meta.Keeper_meta_contract.name in
  let base_path = config.Workspace.base_path in
  Eio_context.with_turn_switch request_sw
  @@ fun () ->
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Eio.Switch.on_release request_sw (fun () -> Keeper_sandbox_factory.cleanup factory);
  match run ~turn_sandbox_factory:(Some factory) with
  | execution ->
    (match
       Eio.Cancel.protect (fun () ->
         deliver ~base_path ~keeper_name ~request_id ~request (Finished execution))
     with
     | Ok () -> async_result ~start_time execution
     | Error detail ->
       Log.Keeper.warn
         ~keeper_name
         "execute background %s: receipt not written: %s"
         request_id
         detail;
       Tool_result.make_err
         ~tool_name
         ~class_:Tool_result.Runtime_failure
         ~start_time
         ~effect_disposition:Tool_result.Proven_post_effect
         (Printf.sprintf "The command ended but its receipt was not written: %s" detail))
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    let cause = raised_cause ~detail:(Printexc.to_string exn) in
    Eio.Cancel.protect (fun () ->
      record_unfinished ~base_path ~keeper_name ~request_id ~request ~cause);
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Runtime_failure
      ~start_time
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      cause
;;

(* [Keeper_msg_async] calls this inside its own cancellation guard for a worker
   it cut off, whether the command was running or had not started. The request
   id is the one [on_accepted] stored. *)
let abort_receipt ~base_path ~keeper_name ~request ~accepted
  (Keeper_msg_async.Worker_cancelled { cancelled_by; reason = _ })
  =
  match Atomic.get accepted with
  | None -> Error "the request id of the background run was not recorded at acceptance"
  | Some request_id ->
    deliver ~base_path ~keeper_name ~request_id ~request
      (Unfinished { cause = cancelled_cause cancelled_by })
;;

let refusal ~class_ ?(effect_disposition = Tool_result.Proven_pre_effect) fields message =
  Keeper_tool_execution.failure
    ~class_
    ~effect_disposition
    (Yojson.Safe.to_string
       (`Assoc ([ "ok", `Bool false; "message", `String message ] @ fields)))
;;

let defer ?continuation_channel ~made_in ~config ~meta ~args run =
  let started = Tool_timing.start () in
  let origin = origin_of_call continuation_channel in
  let keeper_name = meta.Keeper_meta_contract.name in
  let base_path = config.Workspace.base_path in
  match meta.keeper_id with
  | None ->
    refusal
      ~class_:Tool_result.Dependency_unavailable
      []
      "run_in_background needs a permanent Keeper identity to deliver the result. \
       Use foreground Execute. Nothing was started."
  | Some _ when not (Keeper_client_tool_outbox_wake.route_can_consume meta) ->
    refusal
      ~class_:Tool_result.Dependency_unavailable
      []
      "run_in_background needs a runtime route that can receive tool-result \
       receipts, and this Keeper's route cannot. Nothing was started."
  | Some keeper_id ->
    (match Keeper_msg_async.server_background_switch () with
    | Error error ->
      refusal
        ~class_:Tool_result.Dependency_unavailable
        [ "error", Keeper_msg_async.submit_error_to_json error ]
        "The server-lifetime switch is not available. Nothing was started."
    | Ok background_sw ->
      (* The request record and the receipts are files on disk. They keep the
         arguments with credential patterns masked, as the tool-call ledger
         does; [run] has the arguments as the model sent them. *)
      let request =
        { keeper_id; arguments = Observability_redact.redact_json_value args; origin; made_in }
      in
      let accepted = Atomic.make None in
      (match
         Keeper_msg_async.submit_with_request_id
           ~request_context:(request_context request)
           ~on_accepted:(fun request_id ->
             Atomic.set accepted (Some request_id);
             Ok ())
           ~on_worker_aborted:
             (abort_receipt ~base_path ~keeper_name ~request ~accepted)
           ~background_sw
           ~base_path
           ~caller:keeper_name
           ~f:(fun ~request_id request_sw ->
             worker ~config ~meta ~request ~run ~request_id request_sw)
           ~keeper_name
           ()
       with
       | Error error ->
         refusal
           ~class_:Tool_result.Runtime_failure
           [ "error", Keeper_msg_async.submit_error_to_json error ]
           "The background run was not accepted. Nothing was started."
       | Ok { Keeper_msg_async.request_id; acceptance = Durably_accepted } ->
         Log.Keeper.info ~keeper_name "execute background %s durably accepted" request_id;
         Keeper_tool_execution.success_data
           (started_json
              ~request_id
              ~elapsed_ms:(Float.to_int (Tool_timing.elapsed_ms started)))
       | Ok
           { Keeper_msg_async.request_id
           ; acceptance = Reconciliation_required { reason }
           } ->
         Log.Keeper.warn
           ~keeper_name
           "execute background %s acceptance uncertain: %s"
           request_id
           reason;
         refusal
           ~class_:Tool_result.Runtime_failure
           ~effect_disposition:Tool_result.Effect_outcome_unknown
           [ "request_id", `String request_id; "reason", `String reason ]
           "The background run may have started. Its acceptance could not be \
            confirmed. Inspect the state the command changes before running it \
            again."))
;;

(* A record without a decodable origin names no channel, so its receipt says
   why rather than borrowing one. *)
let request_origin fields =
  match List.assoc_opt origin_field fields with
  | None ->
    Keeper_continuation_channel.unrouted "the request record of this run names no origin"
  | Some json ->
    (match Keeper_continuation_channel.of_yojson json with
     | Ok channel -> channel
     | Error detail ->
       Keeper_continuation_channel.unrouted
         ("the origin in the request record of this run does not decode: " ^ detail))
;;

(* A record that names no turn, or one that does not decode, leaves it unsaid:
   the result then counts as one of an earlier conversation. *)
let request_turn fields =
  Option.bind (List.assoc_opt turn_field fields) (fun json ->
    Result.to_option (Ids.Turn_ref.of_yojson json))
;;

let request (entry : Keeper_msg_async.entry) =
  let open Option.Syntax in
  let* context = entry.request_context in
  match List.assoc_opt context_key context with
  | Some (`Assoc fields) ->
    let* arguments = List.assoc_opt arguments_field fields in
    (match List.assoc_opt keeper_id_field fields with
     | Some (`String id) ->
       let* keeper_id = Result.to_option (Keeper_id.Uid.of_string id) in
       Some { keeper_id; arguments; origin = request_origin fields; made_in = request_turn fields }
     | _ -> None)
  | _ -> None
;;

let source_lost_cause = function
  | Outbox.Known _ -> "The run has no worker and left no receipt. " ^ effect_unknown
  | Outbox.Unknown ->
    "The request record of this run does not hold its command. The run has no \
     worker and left no receipt. "
    ^ effect_unknown
;;

(* The wait that asked for this run is resolved by the caller afterwards, so
   this does not wake the Keeper: a wake before the wait is resolved would
   find the receipt owned and read nothing. *)
let retain_source_lost_receipt ~base_path ~keeper_name ~request_id ~request =
  let open Result.Syntax in
  (* The Owner serializes this write with metadata removal. A stale
     inspection must not recreate a directory, even for an unknown run. *)
  let* current = read_recipient ~base_path ~keeper_name in
  match current with
  | None -> Error "no Keeper remains to receive the lost run"
  | Some meta ->
    let* held = holds_receipt ~base_path ~keeper_name ~request_id in
    if held then Ok ()
    else (
      match request with
      | Some run when belongs_to meta run ->
        retain_run ~base_path ~meta ~request_id ~request:run
          (Unfinished { cause = source_lost_cause (Outbox.Known run.arguments) })
      (* Nothing in it but the host's own words. *)
      | Some _ | None ->
        Outbox.retain ~base_path ~keeper_name
          ~origin:
            (Keeper_continuation_channel.unrouted
               "no background Execute record of this Keeper names the origin")
          (receipt ~request_id ~arguments:Outbox.Unknown
             (Unfinished { cause = source_lost_cause Outbox.Unknown })))
;;

let recover ~base_path (entry : Keeper_msg_async.entry) =
  match request entry with
  | None -> ()
  | Some request ->
    record_unfinished ~base_path ~keeper_name:entry.keeper_name
      ~request_id:entry.request_id ~request ~cause:restart_cause
;;

let deliver_unfinished_runs ~base_path =
  match Keeper_msg_async.read_durable_active_inventory ~base_path with
  | Error _ ->
    Log.Server.warn
      "execute background: active request inventory not readable; unfinished runs \
       get no receipt"
  | Ok inventory ->
    List.iter (recover ~base_path) inventory.Keeper_msg_async.entries
;;

module For_testing = struct
  let request_context = request_context
  let recover = recover
  let deliver ~base_path ~keeper_name ~request_id ~request execution =
    deliver ~base_path ~keeper_name ~request_id ~request (Finished execution)
  ;;
  let receipt_of_unfinished ~request_id ~arguments ~cause =
    receipt ~request_id ~arguments:(Outbox.Known arguments) (Unfinished { cause })
  ;;

  let receipt_of_execution ~request_id ~arguments execution =
    receipt ~request_id ~arguments:(Outbox.Known arguments) (Finished execution)
  ;;

  let started_json = started_json
  let restart_cause = restart_cause
  let holds_receipt = holds_receipt
end
