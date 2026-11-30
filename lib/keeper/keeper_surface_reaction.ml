type request =
  { channel_id : string option
  ; message_id : Discord_rest_client.snowflake
  ; emoji : Discord_rest_client.reaction_emoji
  }

let message_id_of_string value =
  Discord_rest_client.snowflake_of_string value
  |> Result.map_error (fun detail -> "message_id: " ^ detail)
;;

let request_of_args args =
  let open Result.Syntax in
  let* fields =
    match args with
    | `Assoc fields -> Ok fields
    | _ -> Error "keeper_surface_react arguments must be an object"
  in
  let text name =
    match List.assoc_opt name fields with
    | None | Some `Null -> Ok None
    | Some (`String value) ->
      (match String.trim value with
       | "" -> Ok None
       | value -> Ok (Some value))
    | Some _ -> Error (name ^ " must be a string")
  in
  let required name =
    let* value = text name in
    match value with
    | Some value -> Ok value
    | None -> Error (name ^ " is required")
  in
  let* channel_id = text "channel_id" in
  let* message_id = required "message_id" in
  let* message_id = message_id_of_string message_id in
  let* emoji = required "emoji" in
  let* emoji = Discord_rest_client.reaction_emoji_of_string emoji in
  Ok { channel_id; message_id; emoji }
;;

type reaction =
  { channel_id : Discord_rest_client.snowflake
  ; message_id : Discord_rest_client.snowflake
  ; emoji : Discord_rest_client.reaction_emoji
  }

let channel_text (reaction : reaction) =
  Discord_rest_client.snowflake_to_string reaction.channel_id
;;

let message_text (reaction : reaction) =
  Discord_rest_client.snowflake_to_string reaction.message_id
;;

let emoji_text (reaction : reaction) =
  Discord_rest_client.reaction_emoji_to_string reaction.emoji
;;

let gate_input reaction =
  `Assoc
    [ "connector", `String Keeper_surface_post.discord_label
    ; "channel_id", `String (channel_text reaction)
    ; "message_id", `String (message_text reaction)
    ; "emoji", `String (emoji_text reaction)
    ]
;;

let of_gate_input input =
  match input with
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "channel_id", `String channel_id
       ; "connector", `String connector
       ; "emoji", `String emoji
       ; "message_id", `String message_id
       ]
       when String.equal connector Keeper_surface_post.discord_label ->
       let open Result.Syntax in
       let* channel_id =
         Discord_rest_client.snowflake_of_string channel_id
         |> Result.map_error (fun detail ->
           "approved connector_reaction channel_id: " ^ detail)
       in
       let* message_id =
         message_id_of_string message_id
         |> Result.map_error (fun detail -> "approved connector_reaction " ^ detail)
       in
       let* parsed = Discord_rest_client.reaction_emoji_of_string emoji in
       if String.equal (Discord_rest_client.reaction_emoji_to_string parsed) emoji
       then Ok { channel_id; message_id; emoji = parsed }
       else Error "approved connector_reaction emoji is not canonical"
     | _ ->
       Error
         "approved connector_reaction input must be exactly a discord connector, \
          channel_id, message_id and emoji")
  | _ -> Error "approved connector_reaction input must be an object"
;;

let call_summary reaction =
  Printf.sprintf
    "%s %s react %s to message %s"
    Keeper_surface_post.discord_label
    (channel_text reaction)
    (emoji_text reaction)
    (message_text reaction)
;;

let result_json reaction =
  Yojson.Safe.to_string
    (`Assoc
        [ "ok", `Bool true
        ; "surface", `String Keeper_surface_post.discord_label
        ; "channel_id", `String (channel_text reaction)
        ; "message_id", `String (message_text reaction)
        ; "emoji", `String (emoji_text reaction)
        ])
;;
