type request =
  { channel_id : string option
  ; message_id : Discord_rest_client.snowflake
  ; name : Discord_rest_client.thread_name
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
    | _ -> Error "keeper_surface_start_thread arguments must be an object"
  in
  let text field =
    match List.assoc_opt field fields with
    | None | Some `Null -> Ok None
    | Some (`String value) ->
      (match String.trim value with
       | "" -> Ok None
       | value -> Ok (Some value))
    | Some _ -> Error (field ^ " must be a string")
  in
  let required field =
    let* value = text field in
    match value with
    | Some value -> Ok value
    | None -> Error (field ^ " is required")
  in
  let* channel_id = text "channel_id" in
  let* message_id = required "message_id" in
  let* message_id = message_id_of_string message_id in
  let* name = required "name" in
  let* name = Discord_rest_client.thread_name_of_string name in
  Ok { channel_id; message_id; name }
;;

type thread =
  { channel_id : Discord_rest_client.snowflake
  ; message_id : Discord_rest_client.snowflake
  ; name : Discord_rest_client.thread_name
  }

let channel_text (thread : thread) =
  Discord_rest_client.snowflake_to_string thread.channel_id
;;

let message_text (thread : thread) =
  Discord_rest_client.snowflake_to_string thread.message_id
;;

let name_text (thread : thread) =
  Discord_rest_client.thread_name_to_string thread.name
;;

let gate_input thread =
  `Assoc
    [ "connector", `String Keeper_surface_post.discord_label
    ; "channel_id", `String (channel_text thread)
    ; "message_id", `String (message_text thread)
    ; "name", `String (name_text thread)
    ]
;;

let of_gate_input input =
  match input with
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "channel_id", `String channel_id
       ; "connector", `String connector
       ; "message_id", `String message_id
       ; "name", `String name
       ]
       when String.equal connector Keeper_surface_post.discord_label ->
       let open Result.Syntax in
       let* channel_id =
         Discord_rest_client.snowflake_of_string channel_id
         |> Result.map_error (fun detail ->
           "approved connector_thread channel_id: " ^ detail)
       in
       let* message_id =
         message_id_of_string message_id
         |> Result.map_error (fun detail -> "approved connector_thread " ^ detail)
       in
       let* parsed = Discord_rest_client.thread_name_of_string name in
       if String.equal (Discord_rest_client.thread_name_to_string parsed) name
       then Ok { channel_id; message_id; name = parsed }
       else Error "approved connector_thread name is not canonical"
     | _ ->
       Error
         "approved connector_thread input must be exactly a discord connector, \
          channel_id, message_id and name")
  | _ -> Error "approved connector_thread input must be an object"
;;

let call_summary thread =
  Printf.sprintf
    "%s %s start thread \"%s\" from message %s"
    Keeper_surface_post.discord_label
    (channel_text thread)
    (name_text thread)
    (message_text thread)
;;

let result_json thread ~thread_id =
  Yojson.Safe.to_string
    (`Assoc
        [ "ok", `Bool true
        ; "surface", `String Keeper_surface_post.discord_label
        ; "channel_id", `String (channel_text thread)
        ; "message_id", `String (message_text thread)
        ; "name", `String (name_text thread)
        ; "thread_id", `String (Discord_rest_client.snowflake_to_string thread_id)
        ])
;;
