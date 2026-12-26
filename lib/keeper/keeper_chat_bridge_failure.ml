(* See [keeper_chat_bridge_failure.mli]. *)

module Content = Keeper_chat_bridge_content
module Events = Keeper_chat_events
module State = Keeper_chat_bridge_state

(* Every call that will get no result loses its row, under one error each. *)
let quarantine_open_calls ?(selected = fun _ -> true) (t : State.t) ~kind ~reason : State.t * _ =
  let selected_tool (tool : State.tool) = selected tool.occurrence.block_index in
  let lost = List.filter selected_tool (State.tools_owed_a_result t) in
  let errors =
    List.map
      (fun (tool : State.tool) ->
         State.call_error t (State.call_of_tool tool)
           ~index:tool.occurrence.block_index ~reason kind)
      lost
  in
  let blocks =
    State.Blocks.map
      (fun (block : State.block) : State.block ->
         match block with
         | Tool tool when selected_tool tool && State.loses_row t tool.occurrence ->
           Broken_tool (State.call_of_tool tool)
         | Tool _ | Broken_tool _ | Native_tool _ | Ended_native_tool _ | Non_tool _ ->
           block)
      t.response.blocks
  in
  let rows = List.map (fun (tool : State.tool) -> tool.occurrence) lost in
  ( { t with
      response = { t.response with blocks }
    ; quarantined = List.rev_append rows t.quarantined
    }
  , errors )
;;

let poison ?diagnostic (t : State.t) ~kind ~reason =
  let quarantined, errors = quarantine_open_calls t ~kind ~reason in
  let report =
    match errors with
    | [] -> [ Option.value diagnostic ~default:(State.protocol_error ~reason kind) ]
    | _ :: _ -> errors
  in
  let ended = Content.end_all quarantined in
  State.says
    { ended with
      response = { ended.response with disposition = Poisoned; message_open = false }
    }
    (report @ Content.open_ends t)
;;

let cut_calls t ~selected =
  let kind = Events.Tool_call_incomplete in
  let quarantined, errors =
    quarantine_open_calls ~selected t ~kind ~reason:(Events.public_protocol_error_message_of_kind kind)
  in
  State.says quarantined errors
;;

let cut t ~reason =
  let quarantined, errors =
    quarantine_open_calls t ~kind:Events.Sse_stream_incomplete ~reason
  in
  State.says
    { quarantined with response = { quarantined.response with disposition = Cut } }
    errors
;;

(* Whether a provider stream is open and still owes its end: an event of the
   response arrived and its message has not stopped. A request the provider
   refused before streaming leaves no scope when it was the first of its
   attempt, and otherwise the scope of the response before it, whose message
   stopped. *)
let is_unfinished (t : State.t) =
  match t.response.scope, t.response.phase with
  | None, (Accepting_content | Stop_reason_seen _ | Message_stopped)
  | Some _, Message_stopped -> false
  | Some _, (Accepting_content | Stop_reason_seen _) -> true
;;

let abandon (t : State.t) =
  match State.tools_owed_a_result t, t.response.disposition with
  | _ :: _, _ ->
    poison t ~kind:Events.Tool_attempt_superseded
      ~reason:"tool occurrence superseded by a new runtime attempt"
  | [], Live when is_unfinished t ->
    poison t ~kind:Events.Sse_stream_incomplete
      ~reason:"stream left unfinished when a new runtime attempt started"
  | [], (Live | Cut | Poisoned) -> State.silent t
;;

let fail_stream (t : State.t) ~reason =
  match t.response.disposition with
  | Live when is_unfinished t || not (List.is_empty (State.tools_owed_a_result t)) ->
    poison t ~kind:Events.Sse_stream_incomplete ~reason
  | Live | Cut | Poisoned -> State.silent t
;;
