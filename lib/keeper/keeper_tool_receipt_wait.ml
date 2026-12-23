open Result.Syntax
module Outbox = Keeper_client_tool_outbox

let refusal ~class_ detail =
  Keeper_tool_execution.failure
    ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect
    (Yojson.Safe.to_string (`Assoc [ "ok", `Bool false; "message", `String detail ]))
;;

(* What the model named: the id Execute returned for a background run, or the
   schedule id of a Keeper wake whose delivery is [receipt]. The wait itself is
   recorded under the id the receipt will carry: the request id of the run, and
   for a schedule its receipt key. *)
type target =
  | Run of string
  | Schedule of string

(* A field the call may leave out. Absent or null is no id. *)
let optional_id name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) ->
    if String.equal value "" then Error (name ^ " is empty") else Ok (Some value)
  | Some _ -> Error ("field " ^ name ^ " must be a string")
;;

let target_of_args args =
  let* fields =
    Agent_core.Execution_json.object_fields
      ~context:"keeper_receipt_wait input"
      ~required:[]
      ~optional:[ "request_id"; "schedule_id" ]
      args
  in
  let* request_id = optional_id "request_id" fields in
  let* schedule_id = optional_id "schedule_id" fields in
  match request_id, schedule_id with
  | Some id, None -> Ok (Run id)
  | None, Some id -> Ok (Schedule id)
  | None, None -> Error "give request_id or schedule_id"
  | Some _, Some _ -> Error "give request_id or schedule_id, not both"
;;

(* A closed run of this Keeper with no receipt in the outbox had its receipt
   delivered and acknowledged already. Nothing is left to wait for. *)
let waitable_run ~base_path ~(meta : Keeper_meta_contract.keeper_meta) request_id =
  let keeper_name = meta.name in
  let absent =
    Error
      ( Tool_result.Workflow_rejection
      , "No background run of this Keeper has this request_id." )
  in
  match
    Keeper_msg_async.load_canonical_request ~base_path ~caller:keeper_name request_id
  with
  | Keeper_msg_async.Absent | Keeper_msg_async.Rejected _ -> absent
  | Keeper_msg_async.Unreadable reason ->
    Error
      ( Tool_result.Dependency_unavailable
      , Printf.sprintf "The request record cannot be read: %s" reason )
  | Keeper_msg_async.Found request ->
    let asked_by_this_keeper run =
      Option.exists
        (Keeper_execute_background.belongs_to meta)
        (Keeper_execute_background.request run)
    in
    (match request with
     | Keeper_msg_async.Open run when asked_by_this_keeper run -> Ok ()
     | Keeper_msg_async.Closed run when asked_by_this_keeper run ->
       (match Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt with
        | Error detail ->
          Error
            ( Tool_result.Dependency_unavailable
            , Printf.sprintf "The receipt outbox cannot be read: %s" detail )
        | Ok snapshot ->
          if Outbox.contains_call snapshot ~call_id:request_id
          then Ok ()
          else
            Error
              ( Tool_result.Workflow_rejection
              , "This run has ended and its receipt is no longer waiting." ))
     | Keeper_msg_async.Open _ | Keeper_msg_async.Closed _ -> absent)
;;

(* A schedule whose wake delivers a receipt and has not ended will write one. An
   ended one has either written it, and it waits in the outbox, or ended
   without, and nothing will arrive. The answer is the id the wait is recorded
   under: the schedule's receipt key. *)
let waitable_schedule ~base_path ~keeper_name schedule_id =
  match Keeper_receipt_wait_source.find_schedule ~base_path ~keeper_name schedule_id with
  | Error detail ->
    Error
      ( Tool_result.Dependency_unavailable
      , Printf.sprintf "The schedule cannot be read: %s" detail )
  | Ok Keeper_receipt_wait_source.No_row ->
    Error
      ( Tool_result.Workflow_rejection
      , "No wake of this Keeper has this schedule_id." )
  | Ok Keeper_receipt_wait_source.Row_delivers_to_queue ->
    Error
      ( Tool_result.Workflow_rejection
      , "This wake delivers a queue message, not a receipt. Create it with delivery \
         receipt." )
  | Ok Keeper_receipt_wait_source.Row_delivers_to_patchbay ->
    Error
      ( Tool_result.Workflow_rejection
      , "This occurrence emits a Patchbay tick. Use delivery receipt for a waitable schedule." )
  | Ok
      (Keeper_receipt_wait_source.Row_receipt
         { receipt_key; state = Keeper_receipt_wait_source.Waiting }) ->
    Ok (Schedule_supported_kinds.receipt_key_to_string receipt_key)
  | Ok
      (Keeper_receipt_wait_source.Row_receipt
         { receipt_key; state = Keeper_receipt_wait_source.Ended }) ->
    let wait_id = Schedule_supported_kinds.receipt_key_to_string receipt_key in
    (match Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt with
     | Error detail ->
       Error
         ( Tool_result.Dependency_unavailable
         , Printf.sprintf "The receipt outbox cannot be read: %s" detail )
     | Ok snapshot ->
       if Outbox.contains_call snapshot ~call_id:wait_id
       then Ok wait_id
       else
         Error
           ( Tool_result.Workflow_rejection
           , "This wake has ended and its receipt is no longer waiting." ))
;;

(* The id the wait is recorded under, when the target can be waited for. *)
let waitable ~base_path ~meta = function
  | Run request_id ->
    Result.map
      (fun () -> request_id)
      (waitable_run ~base_path ~meta request_id)
  | Schedule schedule_id -> waitable_schedule ~base_path ~keeper_name:meta.name schedule_id
;;

(* An execution that already waits for the request keeps it. Another
   execution's wait is refused at the end of the turn too, in the transaction
   that records the wait; this read only lets the model hear it now. The
   journal is read outside the Owner, so a wait that starts after this read is
   still caught by that transaction. *)
let not_waited_by_another ~base_path ~keeper_name ~scope request_id =
  match Keeper_receipt_wait_resolution.request_owner ~base_path ~keeper_name ~request_id with
  | Error detail -> Error (Tool_result.Dependency_unavailable, detail)
  | Ok owner ->
    if Keeper_receipt_wait_state.visible_to ~viewer:(Some scope) ~owner
    then Ok ()
    else
      Error
        ( Tool_result.Workflow_rejection
        , "Another conversation of this Keeper already waits for the receipt of this \
           request." )
;;

let handle
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~execution_scope
      ~args
  =
  (* Every run is offered the wait. One that
     serves no conversation has no turn to end on a receipt, whatever the call
     names, so it is refused before anything is read. *)
  match execution_scope with
  | None ->
    refusal ~class_:Tool_result.Workflow_rejection
      "This run serves no conversation, so it has no turn to end on a receipt. Nothing \
       needs waiting for here: the receipt of a background Execute run, or of a \
       schedule created with delivery receipt, joins this Keeper's queue when it arrives \
       and a later run reads it."
  | Some scope ->
    (match target_of_args args with
     | Error detail -> refusal ~class_:Tool_result.Policy_rejection detail
     | Ok target ->
       let base_path = config.Workspace.base_path in
       let keeper_name = meta.Keeper_meta_contract.name in
       (match
          Result.bind (waitable ~base_path ~meta target) (fun request_id ->
            Result.map
              (fun () -> request_id)
              (not_waited_by_another ~base_path ~keeper_name ~scope request_id))
        with
        | Error (class_, detail) -> refusal ~class_ detail
        | Ok request_id ->
          let named =
            match target with
            | Run _ -> []
            | Schedule schedule_id -> [ "schedule_id", `String schedule_id ]
          in
          Keeper_tool_execution.success_data
            (`Assoc
                ([ "ok", `Bool true
                 ; "status", `String "waiting"
                 ; "request_id", `String request_id
                 ]
                 @ named
                 @ [ ( "message"
                     , `String
                         "This turn ends here. A later run of this conversation starts \
                          with the receipt of this request." )
                   ]))
          |> Keeper_tool_execution.with_receipt_wait_receipt ~request_id))
;;

(* Reads the answer [handle] gives when it accepts a wait. *)
let request_id_of_answer content =
  let* answer =
    match Yojson.Safe.from_string content with
    | answer -> Ok answer
    | exception Yojson.Json_error detail -> Error detail
  in
  let* fields =
    Agent_core.Execution_json.object_fields
      ~context:"answer"
      ~required:[ "ok"; "status"; "request_id"; "message" ]
      ~optional:[ "schedule_id" ]
      answer
  in
  Agent_core.Execution_json.string_field "request_id" fields
;;

let accepted_waits settled =
  let is_receipt_wait tool_name =
    Keeper_tool_answer.resolve tool_name
    = Keeper_tool_answer.Keeper_handler Keeper_tool_descriptor.Tool_receipt_wait
  in
  let* newest_first =
    List.fold_left
      (fun earlier (call : Agent_core.Agent.Execution_projection.settled_tool_invocation) ->
         let* earlier = earlier in
         match call.result with
         | Llm_provider.Types.ToolResult
             { outcome = Llm_provider.Types.Tool_succeeded; content; _ }
           when is_receipt_wait call.tool_name ->
           let* request_id =
             request_id_of_answer content
             |> Result.map_error (Printf.sprintf "recorded keeper_receipt_wait result: %s")
           in
           Ok (request_id :: earlier)
         | ToolResult { outcome = Tool_succeeded | Tool_failed _; _ }
         | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
         | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _ -> Ok earlier)
      (Ok [])
      settled
  in
  Ok (List.rev newest_first)
;;
