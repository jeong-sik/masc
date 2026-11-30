module State = Channel_gate_discord_state

type unread =
  | Binding_changed
  | Discord_unconfigured
  | Original_unavailable
  | Original_mismatch
  | Deadline_exceeded

type reply =
  | Not_a_reply
  | Reply of
      { message_id : string
      ; author_id : string
      ; author_name : string option
      ; by_this_keeper : bool
      ; content : string
      ; attachment_names : string list
      }
  | Reply_target_deleted of { message_id : string }
  | Reply_target_not_returned of { message_id : string }
  | Reply_unchecked of unread

type t =
  { location : (string * string) list
  ; replies : (string * reply) list
  }

(* Discord's MessageType REPLY. Other types also carry [message_reference]
   (pins, thread starters, forwards), and none of them answers a message. *)
let reply_message_type = 19

let unread_reason = function
  | Binding_changed -> "the Discord channel binding changed"
  | Discord_unconfigured -> "the Discord bot is not configured"
  | Original_unavailable -> "the original Discord message could not be read"
  | Original_mismatch -> "Discord returned a different message"
  | Deadline_exceeded -> "the Discord message read timed out"
;;

let field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let string_field name value =
  match field name value with
  | Some (`String value) when String.trim value <> "" -> Some value
  | _ -> None
;;

let location ~recall ~guild_id ~channel_id ~channel_name ~parent_channel_id ~message_ids =
  let line key value = [ key, value ] in
  let optional key = function
    | None -> []
    | Some value -> line key value
  in
  let channel_name =
    match channel_name with
    | Some _ -> channel_name
    | None -> recall Keeper_connector_names.Channel ~id:channel_id
  in
  (match guild_id with
   | None -> line "direct_message" "true"
   | Some guild_id ->
     optional "server_name" (recall Keeper_connector_names.Server ~id:guild_id))
  @ line "channel_id" channel_id
  @ optional "channel_name" channel_name
  @ (match parent_channel_id with
     | None -> []
     | Some parent_id ->
       line "thread_parent_channel_id" parent_id
       @ optional
           "thread_parent_channel_name"
           (recall Keeper_connector_names.Channel ~id:parent_id))
  @ (match message_ids with
     | [] -> []
     | [ message_id ] -> line "message_id" message_id
     | message_ids -> line "message_ids" (String.concat ", " message_ids))
;;

let attachment_names message =
  match field "attachments" message with
  | Some (`List attachments) -> List.filter_map (string_field "filename") attachments
  | _ -> []
;;

let reply_of_referenced ~referenced ~message_id ~bot_user_id ~keeper_name =
  match field "author" referenced with
  | None -> Reply_target_not_returned { message_id }
  | Some author ->
    (match string_field "id" author with
     | None -> Reply_target_not_returned { message_id }
     | Some author_id ->
       let self : Connector_self_mention.t =
         match bot_user_id with
         | None -> Connector_self_mention.Bot_user_id_unknown
         | Some bot_user_id ->
           Connector_self_mention.Bound_keeper { bot_user_id; keeper_name }
       in
       let raw_content =
         match field "content" referenced with
         | Some (`String content) -> content
         | _ -> ""
       in
       Reply
         { message_id
         ; author_id
         ; author_name = Discord_gateway_state.user_display_name author
         ; by_this_keeper =
             (match bot_user_id with
              | Some bot_user_id -> String.equal bot_user_id author_id
              | None -> false)
         ; content =
             Discord_gateway_state.render_content
               ~self
               ~resolved_mentions:
                 (Discord_gateway_state.resolved_mentions_of_message referenced)
               raw_content
         ; attachment_names = attachment_names referenced
         })
;;

let reply_of_message ~channel_id ~message_id ~bot_user_id ~keeper_name message =
  if string_field "channel_id" message <> Some channel_id
     || string_field "id" message <> Some message_id
  then Error Original_mismatch
  else
    match field "type" message with
    | Some (`Int kind) when kind = reply_message_type ->
      (match Option.bind (field "message_reference" message) (string_field "message_id") with
       | None -> Error Original_mismatch
       | Some target_id ->
         Ok
           (match field "referenced_message" message with
            | Some `Null -> Reply_target_deleted { message_id = target_id }
            | Some (`Assoc _ as referenced) ->
              reply_of_referenced ~referenced ~message_id:target_id ~bot_user_id ~keeper_name
            | Some _ | None -> Reply_target_not_returned { message_id = target_id }))
    | _ -> Ok Not_a_reply
;;

let quoted text =
  String.split_on_char '\n' text
  |> List.map (fun line ->
    "> " ^ String.concat "" (String.split_on_char '\r' line))
;;

let one_line value =
  String.map (fun c -> if c = '\n' || c = '\r' || c = '\t' then ' ' else c) value
  |> String.trim
;;

let reply_lines ~message_id:replying = function
  | Not_a_reply -> []
  | Reply { message_id; author_id; author_name; by_this_keeper; content; attachment_names } ->
    let author =
      if by_this_keeper
      then "your own message"
      else
        Printf.sprintf
          "a message by %s (user_id %s)"
          (match author_name with
           | Some name -> one_line name
           | None -> author_id)
          author_id
    in
    let body = if String.trim content = "" then [] else quoted content in
    let attached =
      match attachment_names with
      | [] -> []
      | names -> [ "> [attached: " ^ one_line (String.concat ", " names) ^ "]" ]
    in
    let body =
      match body @ attached with
      | [] -> [ "> (no text)" ]
      | lines -> lines
    in
    Printf.sprintf
      "[message_id %s replies to %s, message_id %s]"
      replying
      author
      message_id
    :: body
  | Reply_target_deleted { message_id } ->
    [ Printf.sprintf
        "[message_id %s replies to a deleted message, message_id %s]"
        replying
        message_id
    ]
  | Reply_target_not_returned { message_id } ->
    [ Printf.sprintf
        "[message_id %s replies to message_id %s, which Discord did not return]"
        replying
        message_id
    ]
  | Reply_unchecked unread ->
    [ Printf.sprintf
        "[Whether message_id %s replies to another message could not be checked: %s]"
        replying
        (unread_reason unread)
    ]
;;

(* Reads every message under one deadline, so a turn with many messages waits no
   longer than a turn with one. *)
let read_replies ~clock ~keeper_name ~channel_id ~parent_channel_id ~message_ids =
  let unchecked unread =
    List.map (fun message_id -> message_id, Reply_unchecked unread) message_ids
  in
  let bound =
    match
      State.resolve_keeper_for_recorded_channel_result ~channel_id ~parent_channel_id
    with
    | Ok (Some binding) -> String.equal binding.keeper_name keeper_name
    | Ok None | Error _ -> false
  in
  if not bound
  then unchecked Binding_changed
  else
    match Env_config_discord.bot_token_opt () with
    | None -> unchecked Discord_unconfigured
    | Some token ->
      let deadline = Eio.Time.now clock +. Masc_http_client.default_request_timeout_sec in
      let read message_id =
        let open Result.Syntax in
        let snowflake id =
          Discord_rest_client.snowflake_of_string id
          |> Result.map_error (fun _ -> Original_mismatch)
        in
        let* channel_snowflake = snowflake channel_id in
        let* message_snowflake = snowflake message_id in
        let remaining = deadline -. Eio.Time.now clock in
        let* () = if remaining > 0. then Ok () else Error Deadline_exceeded in
        let* message =
          try
            Eio.Time.with_timeout_exn clock remaining (fun () ->
              Discord_rest_client.get_message
                ~clock
                ~token
                ~channel_id:channel_snowflake
                ~message_id:message_snowflake
                ()
              |> Result.map_error (fun error ->
                Log.Server.warn
                  "discord turn context: reading message %s failed: %s"
                  message_id
                  (Format.asprintf "%a" Discord_rest_client.pp_error error);
                Original_unavailable))
          with
          | Eio.Time.Timeout -> Error Deadline_exceeded
        in
        reply_of_message
          ~channel_id
          ~message_id
          ~bot_user_id:(State.current_bot_user_id ())
          ~keeper_name
          message
      in
      List.map
        (fun message_id ->
           ( message_id
           , match read message_id with
             | Ok reply -> reply
             | Error unread -> Reply_unchecked unread ))
        message_ids
;;

let load
      ~base_path
      ~clock
      ~keeper_name
      ~batch_message_ids
      (source : Keeper_chat_operation_payload.decoded_source)
  =
  match source.surface with
  | Surface_ref.Discord
      { guild_id; channel_id; channel_name; parent_channel_id; thread_id = _ } ->
    let recall scope ~id =
      Keeper_connector_names.recall ~base_dir:base_path ~connector:State.channel ~scope ~id
    in
    let message_ids =
      match batch_message_ids with
      | [] -> Option.to_list source.external_message_id
      | ids -> ids
    in
    Some
      { location =
          location
            ~recall
            ~guild_id
            ~channel_id
            ~channel_name
            ~parent_channel_id
            ~message_ids
      ; replies =
          read_replies ~clock ~keeper_name ~channel_id ~parent_channel_id ~message_ids
      }
  | Surface_ref.Dashboard _
  | Surface_ref.Slack _
  | Surface_ref.Webhook _
  | Surface_ref.Agent
  | Surface_ref.Broadcast
  | Surface_ref.Gate _ -> None
;;
