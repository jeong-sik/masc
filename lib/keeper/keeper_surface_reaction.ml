type request =
  | Discord_request of
      { channel_id : string option
      ; message_id : Discord_rest_client.snowflake
      ; emoji : Discord_rest_client.reaction_emoji
      }
  | Slack_request of
      { channel_id : string option
      ; message_ts : string
      ; emoji : Slack_rest_client.reaction_name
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
  let* surface = required "surface" in
  let* channel_id = text "channel_id" in
  let* message_id = required "message_id" in
  let* emoji = required "emoji" in
  match Keeper_continuation_channel.kind_of_channel_word surface with
  | Keeper_continuation_channel.Kind_discord ->
    let* message_id = message_id_of_string message_id in
    let* emoji = Discord_rest_client.reaction_emoji_of_string emoji in
    Ok (Discord_request { channel_id; message_id; emoji })
  | Keeper_continuation_channel.Kind_slack ->
    let* emoji = Slack_rest_client.reaction_name_of_string emoji in
    Ok (Slack_request { channel_id; message_ts = message_id; emoji })
  | Keeper_continuation_channel.Kind_dashboard
  | Keeper_continuation_channel.Kind_telegram
  | Keeper_continuation_channel.Kind_imessage
  | Keeper_continuation_channel.Kind_keeper
  | Keeper_continuation_channel.Kind_gate_label _
  | Keeper_continuation_channel.Kind_blank ->
    Error
      (Printf.sprintf
         "surface %S takes no reaction; keeper_surface_react reacts on %S or %S"
         surface Keeper_surface_post.discord_label Keeper_surface_post.slack_label)
;;

type reaction =
  | Discord of
      { channel_id : Discord_rest_client.snowflake
      ; message_id : Discord_rest_client.snowflake
      ; emoji : Discord_rest_client.reaction_emoji
      }
  | Slack of
      { channel_id : string
      ; message_ts : string
      ; emoji : Slack_rest_client.reaction_name
      }

(* The connector label and the three texts an approval names. *)
let parts = function
  | Discord { channel_id; message_id; emoji } ->
    ( Keeper_surface_post.discord_label
    , Discord_rest_client.snowflake_to_string channel_id
    , Discord_rest_client.snowflake_to_string message_id
    , Discord_rest_client.reaction_emoji_to_string emoji )
  | Slack { channel_id; message_ts; emoji } ->
    ( Keeper_surface_post.slack_label
    , channel_id
    , message_ts
    , Slack_rest_client.reaction_name_to_string emoji )
;;

let gate_input reaction =
  let connector, channel_id, message_id, emoji = parts reaction in
  `Assoc
    [ "connector", `String connector
    ; "channel_id", `String channel_id
    ; "message_id", `String message_id
    ; "emoji", `String emoji
    ]
;;

let discord_of_gate_input ~channel_id ~message_id ~emoji =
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
  then Ok (Discord { channel_id; message_id; emoji = parsed })
  else Error "approved connector_reaction emoji is not canonical"
;;

let slack_of_gate_input ~channel_id ~message_id ~emoji =
  let open Result.Syntax in
  let* parsed = Slack_rest_client.reaction_name_of_string emoji in
  if String.equal channel_id "" || String.equal message_id "" then
    Error "approved connector_reaction names no Slack channel or message"
  else if String.equal (Slack_rest_client.reaction_name_to_string parsed) emoji
  then Ok (Slack { channel_id; message_ts = message_id; emoji = parsed })
  else Error "approved connector_reaction emoji is not canonical"
;;

let of_gate_input input =
  match input with
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "channel_id", `String channel_id
       ; "connector", `String connector
       ; "emoji", `String emoji
       ; "message_id", `String message_id
       ] ->
       (match Keeper_continuation_channel.kind_of_channel_word connector with
        | Keeper_continuation_channel.Kind_discord
          when String.equal connector Keeper_surface_post.discord_label ->
          discord_of_gate_input ~channel_id ~message_id ~emoji
        | Keeper_continuation_channel.Kind_slack
          when String.equal connector Keeper_surface_post.slack_label ->
          slack_of_gate_input ~channel_id ~message_id ~emoji
        | Keeper_continuation_channel.Kind_discord
        | Keeper_continuation_channel.Kind_slack
        | Keeper_continuation_channel.Kind_dashboard
        | Keeper_continuation_channel.Kind_telegram
        | Keeper_continuation_channel.Kind_imessage
        | Keeper_continuation_channel.Kind_keeper
        | Keeper_continuation_channel.Kind_gate_label _
        | Keeper_continuation_channel.Kind_blank ->
          Error "approved connector_reaction connector must be discord or slack")
     | _ ->
       Error
         "approved connector_reaction input must be exactly a connector, \
          channel_id, message_id and emoji")
  | _ -> Error "approved connector_reaction input must be an object"
;;

let call_summary reaction =
  let connector, channel_id, message_id, emoji = parts reaction in
  Printf.sprintf "%s %s react %s to message %s" connector channel_id emoji message_id
;;

let result_json reaction =
  let connector, channel_id, message_id, emoji = parts reaction in
  Yojson.Safe.to_string
    (`Assoc
        [ "ok", `Bool true
        ; "surface", `String connector
        ; "channel_id", `String channel_id
        ; "message_id", `String message_id
        ; "emoji", `String emoji
        ])
;;
