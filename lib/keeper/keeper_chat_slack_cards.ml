(* See keeper_chat_slack_cards.mli. *)

module Occurrence = struct
  type t = int * int
  let equal (left_scope, left_index) (right_scope, right_index) =
    left_scope = right_scope && left_index = right_index
  let hash = Hashtbl.hash
end

module Occurrence_table = Hashtbl.Make (Occurrence)

type t =
  { cards : Slack_chat_stream.task Occurrence_table.t
  ; mutable rev_order : Occurrence.t list
  }

let create () = { cards = Occurrence_table.create 8; rev_order = [] }

let key (occurrence : Keeper_chat_events.tool_stream_occurrence) =
  occurrence.stream_scope, occurrence.block_index

let card_id (scope, index) = Printf.sprintf "tool-%d-%d" scope index

let in_order t =
  List.rev t.rev_order
  |> List.filter_map (fun key -> Occurrence_table.find_opt t.cards key)

let is_open (card : Slack_chat_stream.task) =
  match card.status with
  | Slack_chat_stream.Task_in_progress -> true
  | Slack_chat_stream.Task_complete | Slack_chat_stream.Task_error -> false

let cards = in_order

let open_cards t = List.filter is_open (in_order t)

let open_card t key ~title =
  if Occurrence_table.mem t.cards key then []
  else begin
    let card =
      { Slack_chat_stream.id = card_id key
      ; title
      ; status = Slack_chat_stream.Task_in_progress
      }
    in
    Occurrence_table.replace t.cards key card;
    t.rev_order <- key :: t.rev_order;
    [ card ]
  end

(* The card as [change] leaves it, when that differs from what Slack shows. *)
let update t key change =
  match Occurrence_table.find_opt t.cards key with
  | None -> []
  | Some card ->
    let changed : Slack_chat_stream.task = change card in
    if changed = card then []
    else begin
      Occurrence_table.replace t.cards key changed;
      [ changed ]
    end

let retitle ~trail occurrence (card : Slack_chat_stream.task) =
  match Keeper_chat_tool_trail.label trail occurrence with
  | Some title -> { card with title }
  | None -> card

let close ~status (card : Slack_chat_stream.task) =
  if is_open card then { card with status } else card

let fail_open t =
  List.concat_map
    (fun key -> update t key (close ~status:Slack_chat_stream.Task_error))
    (List.rev t.rev_order)

let result_status = function
  | Some true -> Slack_chat_stream.Task_error
  | Some false | None -> Slack_chat_stream.Task_complete

let native_status ({ outcome; exit_code } : Runtime_native_tools.completion) =
  match outcome, exit_code with
  | ( Runtime_native_tools.Error_reported
    | Runtime_native_tools.Decline_reported
    | Runtime_native_tools.Result_received { is_error = Some true } ), _ ->
    Slack_chat_stream.Task_error
  | ( Runtime_native_tools.End_observed
    | Runtime_native_tools.Completion_unrecorded
    | Runtime_native_tools.Completion_reported
    | Runtime_native_tools.Result_received { is_error = Some false | None }
    | Runtime_native_tools.Unrecognized_status _ ), Some code when code <> 0 ->
    Slack_chat_stream.Task_error
  | ( Runtime_native_tools.End_observed
    | Runtime_native_tools.Completion_unrecorded
    | Runtime_native_tools.Completion_reported
    | Runtime_native_tools.Result_received { is_error = Some false | None }
    | Runtime_native_tools.Unrecognized_status _ ), (Some _ | None) ->
    Slack_chat_stream.Task_complete

let on_event t ~trail (event : Keeper_chat_events.keeper_chat_event) =
  match event with
  | Tool_call_start { occurrence; tool_call_name; tool_call_id = _ } ->
    let title =
      Option.value ~default:tool_call_name
        (Keeper_chat_tool_trail.label trail occurrence)
    in
    open_card t (key occurrence) ~title
  | Tool_call_admitted { occurrence; _ } | Tool_call_end { occurrence; _ } ->
    update t (key occurrence) (fun card ->
      if is_open card then retitle ~trail occurrence card else card)
  | Tool_result_ready { occurrence; is_error; _ } ->
    update t (key occurrence) (fun card ->
      close ~status:(result_status is_error) (retitle ~trail occurrence card))
  | Native_tool_start { occurrence; tool_call_name = Some title; _ } ->
    open_card t (key occurrence) ~title
  | Native_tool_start { tool_call_name = None; _ } -> []
  | Native_tool_end ({ occurrence; _ }, completion) ->
    update t (key occurrence) (close ~status:(native_status completion))
  | Agent_core_runtime_attempt_started _ -> fail_open t
  | Agent_core_stream_protocol_error { quarantined_occurrence = Some occurrence; _ } ->
    (* The stream bridge quarantined the call's row: no result follows. *)
    update t (key occurrence) (close ~status:Slack_chat_stream.Task_error)
  | Agent_core_stream_protocol_error { quarantined_occurrence = None; _ } -> []
  | Native_tool_progress _ | Tool_call_args _ | Tool_call_args_snapshot _
  | Tool_approval_requested _ | Tool_approval_settled _
  | Tool_transcript_committed _ | Tool_context_block _
  | Text_message_start _ | Text_delta _ | Text_message_end | Reply_details _
  | Run_started _ | Run_finished _ | Event_error _ | Batch_bound _
  | Continuation_checkpoint _ | External_effect_completed _
  | Provider_retry_observed _ | Agent_core_stream_connected
  | Agent_core_stream_ping | Agent_core_stream_message_start _
  | Agent_core_stream_message_delta _ | Agent_core_stream_message_stop _
  | Agent_core_content_block_start _ | Agent_core_content_block_stop _
  | Model_content_activity _ | Agent_core_thinking_delta _
  | Agent_core_thinking_snapshot _ | Agent_core_thinking_signature_delta _
  | Agent_core_media_delta _
  | Link_block _ | Attachment_emitted _ | Image_block _ | Status_block _
  | Audio_block _ ->
    (* The rest of the run is the reply the adapter delivers, not a call. *)
    []
