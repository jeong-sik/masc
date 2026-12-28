module Delivery = Keeper_chat_delivery_identity
module Events = Keeper_chat_events
module Journal = Keeper_chat_event_log

type t =
  { first : Journal.journaled_event
  ; rest : Journal.journaled_event list
  }

let is_start (event : Events.keeper_chat_event) =
  match event with
  | Events.Run_started _ -> true
  | Events.Tool_result_ready _
  | Events.Text_message_end | Events.Agent_core_stream_connected
  | Events.Agent_core_stream_ping | Events.Batch_bound _ | Events.Text_message_start _
  | Events.Text_delta _ | Events.External_effect_completed _
  | Events.Run_finished _ | Events.Event_error _
  | Events.Reply_details _ | Events.Continuation_checkpoint _
  | Events.Provider_retry_observed _
  | Events.Agent_core_runtime_attempt_started _
  | Events.Agent_core_stream_message_start _
  | Events.Agent_core_stream_message_delta _
  | Events.Agent_core_stream_message_stop _
  | Events.Agent_core_content_block_start _
  | Events.Agent_core_content_block_stop _
  | Events.Model_content_activity _
  | Events.Agent_core_thinking_delta _ | Events.Agent_core_thinking_snapshot _
  | Events.Agent_core_thinking_signature_delta _
  | Events.Agent_core_media_delta _
  | Events.Agent_core_stream_protocol_error _
  | Events.Tool_call_start _ | Events.Tool_call_admitted _ | Events.Tool_call_args _
  | Events.Tool_call_args_snapshot _ | Events.Tool_call_end _
  | Events.Native_tool_start _ | Events.Native_tool_end (_, _)
  | Events.Native_tool_progress (_, _)
  | Events.Tool_approval_requested _ | Events.Tool_approval_settled _
  | Events.Tool_transcript_committed _ | Events.Link_block _
  | Events.Attachment_emitted _ | Events.Image_block _
  | Events.Status_block _ | Events.Audio_block _ | Events.Tool_context_block _ -> false
;;

(* From the last event back to the first. [later] holds the events that wait for
   the start of their run. *)
let of_journal entries =
  let runs, later =
    List.fold_left
      (fun (runs, later) (entry : Journal.journaled_event) ->
         if is_start entry.event
         then { first = entry; rest = later } :: runs, []
         else runs, entry :: later)
      ([], [])
      (List.rev entries)
  in
  match later with
  | [] -> runs
  | first :: rest -> { first; rest } :: runs
;;

let entries run = run.first :: run.rest
let first_seq run = run.first.seq

let last_seq run =
  List.fold_left (fun _ (entry : Journal.journaled_event) -> entry.seq) run.first.seq run.rest
;;

let has_start run = is_start run.first.event

let has_end run =
  List.exists
    (fun (entry : Journal.journaled_event) -> Keeper_chat_run_signal.is_terminal entry.event)
    (entries run)
;;

(* JSON framing keeps names that hold any text apart. Joined strings would
   not. *)
let named_key ~operation_id names =
  let canonical = Yojson.Safe.to_string (`List (List.map (fun name -> `String name) names)) in
  Agent_core_sha256.hex canonical
  |> Delivery.Request_id.of_string
  |> Result.map (fun continuation_id ->
    Delivery.Operation_native { operation_id; continuation_id })
;;

let later_run_key ~operation_id ~first_seq =
  named_key ~operation_id [ "run"; string_of_int first_seq ]
;;

let before_run_key ~operation_id ~first_seq =
  named_key ~operation_id [ "before_run"; string_of_int first_seq ]
;;

let cancelled_in_queue_key ~operation_id = named_key ~operation_id [ "cancelled_in_queue" ]

let owns_key run (key : Delivery.delivery_key) =
  match key with
  | Delivery.Operation _ -> first_seq run = 0
  | Delivery.Operation_native { operation_id; continuation_id = _ } ->
    (match later_run_key ~operation_id ~first_seq:(first_seq run) with
     | Ok own -> Delivery.delivery_key_equal own key
     | Error _ -> false)
  | Delivery.Operation_checkpoint _
  | Delivery.Workspace_message _
  | Delivery.Connector_message _
  | Delivery.Approval_lifecycle _
  | Delivery.Autonomous_turn _
  | Delivery.Operator_reply _ -> false
;;
