module D = Keeper_fork_dialogue
module Store = Keeper_chat_store

let in_room (address : D.address) (row : Store.chat_message) =
  match address.route, row.surface with
  | Slack { root; _ },
    Some (Surface_ref.Slack { team_id = Some team; channel_id; thread_ts = Some thread; _ }) ->
    String.equal team address.workspace
    && String.equal channel_id address.channel
    && String.equal thread root
  | Discord _, Some (Surface_ref.Discord { guild_id = Some guild; channel_id; _ }) ->
    String.equal guild address.workspace && String.equal channel_id address.channel
  | Slack _,
    ( None
    | Some
        ( Surface_ref.Slack { team_id = None; _ } | Slack { thread_ts = None; _ }
        | Discord _ | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _ ) )
  | Discord _,
    ( None
    | Some
        ( Surface_ref.Discord { guild_id = None; _ }
        | Slack _ | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _ ) ) ->
    false
;;

let said (row : Store.chat_message) =
  let line fields = Some (`Assoc (fields @ [ "text", `String row.content ])) in
  match row.disposition with
  | Reaction_row _ -> None
  | Conversation | Passive_row | Fork_exchange ->
    if String.trim row.content = "" then None
    else
      match row.role with
      | User ->
        let name =
          match row.speaker with
          | Some { speaker_name = Some name; _ } -> [ "name", `String name ]
          | Some { speaker_name = None; speaker_id = Some id; _ } -> [ "name", `String id ]
          | Some { speaker_name = None; speaker_id = None; _ } | None -> [] in
        line (("from", `String "person") :: name)
      | Assistant -> line [ "from", `String "you" ]
      | System | Request_failure | Tool -> None
;;

let earlier ~base_path ~keeper address =
  match Store.load_result ~base_dir:base_path ~keeper_name:keeper with
  | Error e ->
    Error ("the earlier conversation could not be read: " ^ Keeper_chat_history_page.error_to_string e)
  | Ok rows ->
    Ok (Store.conversation_rows rows |> List.filter (in_room address) |> List.filter_map said)
;;

module For_testing = struct
  let in_room = in_room
end
