let changed_event = "person_keeper_turn_changed"

type t =
  { engine_name : string
  ; wall : unit -> float
  ; elapsed_s : unit -> float
  ; mutable text_tail : string
  ; mutable unsent : bool
  ; mutable sent_at : float option
  }

let start ~engine_name ~wall ~elapsed_s =
  { engine_name = Authz_types.Engine_name.to_string engine_name
  ; wall
  ; elapsed_s
  ; text_tail = ""
  ; unsent = false
  ; sent_at = None
  }
;;

let send t (activity : Keeper_turn_preview.activity) ~elapsed =
  t.unsent <- false;
  t.sent_at <- Some elapsed;
  Sse_announcement.send ~event:changed_event ~keeper_name:t.engine_name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (`Assoc
            [ "type", `String changed_event
            ; "name", `String t.engine_name
            ; "ts_unix", `Float (t.wall ())
            ; "activity", Keeper_turn_preview.activity_to_json activity
            ; "text_tail", `String t.text_tail
            ]))
      (Keeper_event_topic.of_keeper_name t.engine_name))
;;

let observe t (event : Runtime_claude_stream_event.stream_event) =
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
  let elapsed = t.elapsed_s () in
  let due =
    match t.sent_at with
    | None -> true
    | Some sent_at -> elapsed -. sent_at >= Server_turn_preview_broadcast.post_interval_s
  in
  if t.unsent && due
  then
    send
      t
      (if String.equal t.text_tail ""
       then Keeper_turn_preview.Awaiting_response
       else Keeper_turn_preview.Receiving_response)
      ~elapsed
;;

let failed t =
  match t.sent_at with
  | None -> ()
  | Some (_ : float) -> send t Keeper_turn_preview.Failed ~elapsed:(t.elapsed_s ())
;;
