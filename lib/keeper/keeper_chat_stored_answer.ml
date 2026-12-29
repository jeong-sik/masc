open Result.Syntax
module Identity = Keeper_chat_delivery_identity
module Operation = Keeper_chat_operation
module Runner = Keeper_operation_runner

type stored =
  | Nothing
  | Answer of Keeper_chat_store.chat_message * Ids.Turn_ref.t
  | Other_words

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
  | None -> Ok Nothing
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
        | Keeper_chat_store.Role.Assistant, Some turn_ref -> Ok (Answer (row, turn_ref))
        | Keeper_chat_store.Role.Assistant, None
        | ( Keeper_chat_store.Role.User
          | Keeper_chat_store.Role.System
          | Keeper_chat_store.Role.Request_failure
          | Keeper_chat_store.Role.Tool ), _ -> Ok Other_words))
;;

(* {!Keeper_chat_run_signal.visible_text} read off the row: a turn that stopped
   at a checkpoint starts its row with that status, and its words are no answer. *)
let visible_text (row : Keeper_chat_store.chat_message) =
  match row.blocks with
  | Some (Keeper_chat_blocks.Status _ :: _) -> None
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
    then None
    else Some row.content
;;

let delegate_terminal row =
  match visible_text row with
  | None -> Keeper_event_queue.Delegate_no_reply
  | Some text -> Keeper_event_queue.Delegate_replied text
;;

let tell_the_asker ~base_path ~keeper_name ~asked_by ~batch row () =
  let terminal = delegate_terminal row in
  match
    List.fold_left
      (fun told (member : Operation.t) ->
         let* () = told in
         Keeper_delegate_completion_wake.deliver ~not_before:member.created_at ~base_path
           ~asked_by
           ~operation_id:(Operation.Operation_id.to_string member.operation_id)
           ~delegate:keeper_name ~terminal ())
      (Ok ()) batch
  with
  | told -> told
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Printexc.to_string exn)
;;

let read_place ~base_path ~keeper_name (ran : Operation.t) batch =
  let* source = Keeper_chat_operation_payload.source_of_json ran.source in
  let+ stored = find ~base_path ~keeper_name ran in
  match stored with
  | Nothing -> Runner.Empty
  | Other_words -> Runner.Not_an_answer
  | Answer (row, turn_ref) ->
    let answered tell_the_asker =
      Runner.Answered { outcome_ref = Ids.Turn_ref.to_string turn_ref; tell_the_asker }
    in
    (match source.Keeper_chat_operation_payload.continuation_channel with
     | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Gate _ ->
       answered (fun () -> Ok ())
     | Keeper_continuation_channel.Keeper { keeper_name = asked_by } ->
       answered (tell_the_asker ~base_path ~keeper_name ~asked_by ~batch row)
     | Keeper_continuation_channel.Discord _
     | Keeper_continuation_channel.Slack _
     | Keeper_continuation_channel.Telegram _
     | Keeper_continuation_channel.Imessage _
     | Keeper_continuation_channel.Unrouted _ -> Runner.Not_an_answer)
;;

let place ~base_path ~keeper_name = function
  | [] -> Runner.Empty
  | (ran : Operation.t) :: _ as batch ->
    let unread detail =
      Log.Keeper.error ~keeper_name
        "the conversation does not say whether chat operation %s was answered: %s"
        (Operation.Operation_id.to_string ran.operation_id) detail;
      Runner.Not_an_answer
    in
    (match read_place ~base_path ~keeper_name ran batch with
     | Ok place -> place
     | Error detail -> unread detail
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn -> unread (Printexc.to_string exn))
;;
