open Result.Syntax
module Identity = Keeper_chat_delivery_identity
module Operation = Keeper_chat_operation

(* A turn that failed leaves its notice in the same slot, under another role. *)
let find ~base_path ~keeper_name (ran : Operation.t) =
  let* request_id =
    Identity.Request_id.of_string (Operation.Operation_id.to_string ran.operation_id)
  in
  let* row_id =
    Keeper_chat_store_transcript_index.delivered_row_id ~base_dir:base_path ~keeper_name
      { Identity.delivery_key = Identity.Operation request_id
      ; transcript_slot = Identity.Terminal_result
      }
  in
  match row_id with
  | None -> Ok None
  | Some row_id ->
    let* row =
      Keeper_chat_store.find_back ~base_dir:base_path ~keeper_name
        (fun (row : Keeper_chat_store.chat_message) ->
           if String.equal row.id row_id then Some row else None)
    in
    (match row with
     | None -> Error (Printf.sprintf "transcript row %s does not read" row_id)
     | Some row ->
       (match row.role, row.turn_ref with
        | Keeper_chat_store.Role.Assistant, Some turn_ref -> Ok (Some (row, turn_ref))
        | Keeper_chat_store.Role.Assistant, None
        | ( Keeper_chat_store.Role.User
          | Keeper_chat_store.Role.System
          | Keeper_chat_store.Role.Request_failure
          | Keeper_chat_store.Role.Tool ), _ -> Ok None))
;;

(* {!Keeper_chat_run_signal.visible_text} read off the row: a turn that stopped
   at a checkpoint starts its row with that status, and its words are no answer. *)
let delegate_terminal (row : Keeper_chat_store.chat_message) =
  match row.blocks with
  | Some (Keeper_chat_blocks.Status _ :: _) -> Keeper_event_queue.Delegate_no_reply
  | None
  | Some []
  | Some
      (( Keeper_chat_blocks.Text _
       | Keeper_chat_blocks.Heading _
       | Keeper_chat_blocks.Unordered_list _
       | Keeper_chat_blocks.Callout _
       | Keeper_chat_blocks.Table _
       | Keeper_chat_blocks.Code _
       | Keeper_chat_blocks.Mermaid _
       | Keeper_chat_blocks.Chart _
       | Keeper_chat_blocks.Svg _
       | Keeper_chat_blocks.Voice _
       | Keeper_chat_blocks.Attach _
       | Keeper_chat_blocks.Image _
       | Keeper_chat_blocks.Link _
       | Keeper_chat_blocks.Trace _
       | Keeper_chat_blocks.Thinking _ )
       :: _) ->
    if String.equal (String.trim row.content) ""
    then Keeper_event_queue.Delegate_no_reply
    else Keeper_event_queue.Delegate_replied row.content
;;

let answered ~base_path ~keeper_name (ran : Operation.t) batch =
  let* source = Keeper_chat_operation_payload.source_of_json ran.source in
  let settled_with hand =
    let* answer = find ~base_path ~keeper_name ran in
    match answer with
    | None -> Ok None
    | Some (row, turn_ref) ->
      let+ () = hand row in
      Some (Ids.Turn_ref.to_string turn_ref)
  in
  match source.Keeper_chat_operation_payload.continuation_channel with
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Gate _ ->
    settled_with (fun (_ : Keeper_chat_store.chat_message) -> Ok ())
  | Keeper_continuation_channel.Keeper { keeper_name = asked_by } ->
    settled_with (fun row ->
      let terminal = delegate_terminal row in
      List.fold_left
        (fun handed (member : Operation.t) ->
           let* () = handed in
           Keeper_delegate_completion_wake.deliver ~not_before:member.created_at ~base_path
             ~asked_by
             ~operation_id:(Operation.Operation_id.to_string member.operation_id)
             ~delegate:keeper_name ~terminal ())
        (Ok ()) batch)
  | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Slack _
  | Keeper_continuation_channel.Telegram _
  | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Unrouted _ -> Ok None
;;

let hand_over ~base_path ~keeper_name = function
  | [] -> None
  | (ran : Operation.t) :: _ as batch ->
    let unread detail =
      Log.Keeper.error ~keeper_name
        "chat operation %s is settled as unanswered: its stored answer cannot be read or handed over: %s"
        (Operation.Operation_id.to_string ran.operation_id) detail;
      None
    in
    (match answered ~base_path ~keeper_name ran batch with
     | Ok turn_ref -> turn_ref
     | Error detail -> unread detail
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn -> unread (Printexc.to_string exn))
;;
