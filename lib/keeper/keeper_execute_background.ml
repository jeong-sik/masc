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

(* What a receipt says about the command itself when it gave no answer. *)
let effect_unknown =
  "The command may not have started, may have run to its end, or may have \
   stopped partway. Inspect the state it changes before running it again."
;;

let no_effect = "The command was not started, so it changed nothing."
let unanswered message = `Assoc [ "ok", `Bool false; "message", `String message ]

let response_json ~request_id (ending : Keeper_msg_async.ending) =
  let outcome, result =
    match ending with
    | Answered { disposition; output } ->
      Tool_result.string_of_disposition disposition, output
    | Never_started { reason } -> "not_started", unanswered (reason ^ " " ^ no_effect)
    | Cut_off { reason } -> "unfinished", unanswered (reason ^ " " ^ effect_unknown)
  in
  `Assoc
    [ "request_id", `String request_id; "outcome", `String outcome; "result", result ]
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
    ; Keeper_tool_execute_answer.execution_time_field, `Int elapsed_ms
    ]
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

let request (run : _ Keeper_msg_async.record) =
  let open Option.Syntax in
  let* context = run.request_context in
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

type ended_run = Keeper_msg_async.ended Keeper_msg_async.record

(* [Keeper_msg_async] calls this with the end it has saved, again after a stop
   in between or a failed write. The same end makes the same bytes, and the
   outbox names a receipt by its bytes. A Keeper that is gone is told nothing,
   and nothing more is owed to it. *)
let tell ~base_path (run : ended_run) =
  let open Result.Syntax in
  let keeper_name = Keeper_id.Keeper_name.to_string run.keeper_name in
  let nobody_to_tell why =
    Log.Keeper.routine ~keeper_name "execute background %s: %s" run.request_id why;
    Ok ()
  in
  match request run with
  | None -> nobody_to_tell "the record of the run names no Keeper to tell"
  | Some request ->
    Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
      let* current = read_recipient ~base_path ~keeper_name in
      match current with
      | Some meta when belongs_to meta request ->
        retain_run ~base_path ~meta ~request_id:run.request_id ~request run.state.ending
      | Some _ | None -> nobody_to_tell "original Keeper no longer present")
;;

(* The receipt is in the outbox, and no lifecycle lock is held here. The
   maintenance pulse notifies the Keeper of one whose wake does not go
   through. *)
let wake ~base_path (run : ended_run) =
  let keeper_name = Keeper_id.Keeper_name.to_string run.keeper_name in
  match Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name with
  | Ok () -> ()
  | Error (Keeper_client_tool_outbox_wake.Intake_shutdown_reserved operation_id) ->
    Log.Keeper.routine
      ~keeper_name
      "execute background %s: wake held by shutdown operation=%s"
      run.request_id
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
  | Error (Keeper_client_tool_outbox_wake.Notify_failed detail) ->
    Log.Keeper.warn
      ~keeper_name
      "execute background %s: wake deferred: %s"
      run.request_id
      detail
;;

let answer (execution : Keeper_tool_execution.t) : Keeper_msg_async.answer =
  { disposition =
      (match execution.disposition with
       | Tool_result.Completed () -> Tool_result.Completed ()
       | Tool_result.Deferred () -> Tool_result.Deferred ()
       | Tool_result.Failed (_ : Tool_result.tool_failure_class) -> Tool_result.Failed ())
  ; output =
      (match execution.data with
       | Some data -> data
       | None -> `String execution.raw_output)
  }
;;

let run_command ~config ~meta ~run request_sw =
  Eio_context.with_turn_switch request_sw
  @@ fun () ->
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Eio.Switch.on_release request_sw (fun () -> Keeper_sandbox_factory.cleanup factory);
  answer (run ~turn_sandbox_factory:(Some factory))
;;

let settle_open_runs ~base_path =
  let report = Keeper_msg_async.settle_open_runs ~tell:(tell ~base_path) ~base_path in
  List.iter
    (fun (error : Keeper_msg_async.recovery_store_error) ->
       Log.Server.warn "execute background: the open runs cannot be read: %s" error.reason)
    report.store_errors
;;

let recover ~base_path = Keeper_msg_async.recover ~tell:(tell ~base_path) ~base_path

let refusal ~class_ fields message =
  Keeper_tool_execution.failure
    ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect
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
        { keeper_id; arguments = Observability_redact.redact_input_json args; origin; made_in }
      in
      (match
         Keeper_msg_async.submit
           ~request_context:(request_context request)
           ~tell:(tell ~base_path)
           ~wake:(wake ~base_path)
           ~background_sw
           ~base_path
           ~caller:keeper_name
           ~f:(fun ~request_id:_ request_sw -> run_command ~config ~meta ~run request_sw)
           ~keeper_name
           ()
       with
       | Error error ->
         refusal
           ~class_:Tool_result.Runtime_failure
           [ "error", Keeper_msg_async.submit_error_to_json error ]
           "The background run was not accepted. Nothing was started."
       | Ok request_id ->
         Log.Keeper.info ~keeper_name "execute background %s durably accepted" request_id;
         Keeper_tool_execution.success_data
           ~metadata:(Keeper_tool_outcome_metadata.execution_evidence_metadata
                        [ Keeper_command_result.evidence_field (Started request_id) ])
           (started_json
              ~request_id
              ~elapsed_ms:(Float.to_int (Tool_timing.elapsed_ms started)))))
;;

(* A wait is for the receipt of a run, and the sweep found the run closed with
   no receipt in the outbox. The receipt was written then, and another turn
   took it. The end is on the record, so it is told once more. The Owner
   serializes this write with metadata removal: a stale inspection must not
   recreate the directory of a Keeper that is gone.

   The wait is resolved by the caller afterwards, so this does not wake the
   Keeper: a wake before the wait is resolved would find the receipt owned and
   read nothing. *)
let retain_for_wait ~base_path ~keeper_name ~request_id ~(run : ended_run option) =
  let open Result.Syntax in
  let known = Option.bind run (fun run -> Option.map (fun asked -> run, asked) (request run)) in
  let* current = read_recipient ~base_path ~keeper_name in
  match current, known with
  | None, _ -> Error "no Keeper remains to receive the lost run"
  | Some meta, Some (run, request) when belongs_to meta request ->
    retain_run ~base_path ~meta ~request_id ~request run.state.ending
  (* Nothing in it but the host's own words. *)
  | Some _, (Some _ | None) ->
    Outbox.retain ~base_path ~keeper_name
      ~origin:
        (Keeper_continuation_channel.unrouted
           "no background Execute record of this Keeper names the origin")
      (receipt ~request_id ~arguments:Outbox.Unknown
         (Keeper_msg_async.Cut_off { reason = "This Keeper has no record of the run." }))
;;

module For_testing = struct
  let request_context = request_context
  let tell = tell
  let answer = answer

  let receipt ~request_id ~arguments ending =
    receipt ~request_id ~arguments:(Outbox.Known arguments) ending
  ;;

  let started_json = started_json
end
