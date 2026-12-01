(* See server_keeper_chat_snapshot.mli. *)

(* A row with no text gives no message: what else it holds (attachments,
   audio, blocks) is not carried, so the message would be empty. *)
let with_text (row : Keeper_chat_store.chat_message) (message : Ag_ui.snapshot_message) =
  if String.equal row.content "" then None else Some message
;;

let message_of_row (row : Keeper_chat_store.chat_message) : Ag_ui.snapshot_message option =
  match row.role with
  | User -> with_text row (User_message { id = row.id; content = row.content })
  | Assistant -> with_text row (Assistant_message { id = row.id; content = row.content })
  | System ->
    (match row.approval_lifecycle with
     | Some (_ : Keeper_chat_store.approval_lifecycle) ->
       (* An approval step: its facts are typed fields the Dashboard and the
          TUI word themselves, and its text is empty. A 1.0 client does not
          approve (RFC D3 「못 하는 것」). *)
       None
     | None -> with_text row (System_message { id = row.id; content = row.content }))
  | Tool ->
    (match row.tool_call_name with
     | Some name ->
       Some
         (Assistant_tool_call
            { id = row.id; tool_call_id = row.id; name; arguments = row.content })
     | None ->
       (* The read boundary drops a Tool row without a name
          (keeper_chat_store_line_decode.ml), so a loaded row always has one;
          the record type still allows None. *)
       None)
  | Request_failure -> None
;;

let messages_of_rows rows =
  List.filter_map message_of_row (Keeper_chat_store.conversation_rows rows)
;;
