let changed_event = "person_keeper_turn_changed"

type t =
  { engine_name : string
  ; now : unit -> float
  ; mutable text_tail : string
  ; mutable unsent : bool
  ; mutable sent_at : float option
  }

let start ~engine_name ~now =
  { engine_name = Authz_types.Engine_name.to_string engine_name
  ; now
  ; text_tail = ""
  ; unsent = false
  ; sent_at = None
  }
;;

let to_json t ~at =
  let activity : Keeper_turn_preview.activity =
    if String.equal t.text_tail "" then Awaiting_response else Receiving_response
  in
  `Assoc
    [ "type", `String changed_event
    ; "name", `String t.engine_name
    ; "ts_unix", `Float at
    ; "activity", Keeper_turn_preview.activity_to_json activity
    ; "text_tail", `String t.text_tail
    ]
;;

let observe t (event : Runtime_claude_code.stream_event) =
  (match event with
   | Turn_started _ -> t.unsent <- true
   | Text_delta { text; _ } ->
     if not (String.equal text "")
     then (
       t.text_tail
       <- String_util.utf8_suffix ~max_bytes:Keeper_turn_preview.tail_bytes (t.text_tail ^ text);
       t.unsent <- true)
   | Thinking_delta _
   | Child_content_observed _
   | Content_block_stopped _
   | Dynamic_tool_started _
   | Dynamic_tool_finished _
   | Native_tool_started _
   | Native_tool_finished _
   | Native_tool_progress _
   | Native_task_observed _
   | Usage_windows_reported _
   | Provider_retry_observed _
   | Conversation_compacted
   | Usage_reported _
   | Turn_finished _ -> ());
  let at = t.now () in
  let due =
    match t.sent_at with
    | None -> true
    | Some sent_at -> at -. sent_at >= Server_turn_preview_broadcast.post_interval_s
  in
  if t.unsent && due
  then (
    t.unsent <- false;
    t.sent_at <- Some at;
    Sse.broadcast_to Sse.Account_observers (to_json t ~at))
;;
