let id ~guild_id ~channel_id =
  let guild_label =
    match guild_id with
    | Some guild_id when not (String.equal (String.trim guild_id) "") ->
        guild_id
    | Some _ | None -> "dm"
  in
  Printf.sprintf "discord:%s:channel:%s" guild_label channel_id
;;
