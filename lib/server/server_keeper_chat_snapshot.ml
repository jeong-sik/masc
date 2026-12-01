(* See server_keeper_chat_snapshot.mli. *)

let message_of_row (row : Keeper_chat_store.chat_message) : Ag_ui.snapshot_message option =
  match row.role with
  | User -> Some (User_message { id = row.id; content = row.content })
  | Assistant -> Some (Assistant_message { id = row.id; content = row.content })
  | System -> Some (System_message { id = row.id; content = row.content })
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
