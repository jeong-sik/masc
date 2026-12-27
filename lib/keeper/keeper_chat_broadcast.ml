(** SSE broadcast helper for keeper chat persistence events.

    Mirrors [Keeper_registry_broadcast]. *)

let chat_appended_event = "keeper_chat_appended"
let chat_operation_event = "keeper_chat_operation_event"

let audio_clip_to_json (clip : Keeper_chat_types.audio_clip) =
  let base =
    [ ("token", `String clip.token)
    ; ("mime", `String clip.mime)
    ; ("message_text", `String (Observability_redact.redact_text clip.message_text))
    ]
  in
  let with_optional fields =
    fields
    |> fun fs ->
    (match clip.audio_url with
     | None -> fs
     | Some url -> fs @ [ ("audio_url", `String url) ])
    |> fun fs ->
    (match clip.duration_sec with
     | None -> fs
     | Some d -> fs @ [ ("duration_sec", `Float d) ])
    |> fun fs ->
    (match clip.device_id with
     | None -> fs
     | Some id -> fs @ [ ("device_id", `String id) ])
    |> fun fs ->
    if clip.expired then fs @ [ ("expired", `Bool true) ] else fs
  in
  with_optional base

let chat_appended ~keeper_name ?connector ?server_name ?channel_name ?audio () =
  Sse_announcement.send ~event:chat_appended_event ~keeper_name (fun () ->
    let sanitize_opt = function
      | None -> None
      | Some raw -> Keeper_connector_names.sanitize_display_name raw
    in
    let fields =
      [ ("type", `String chat_appended_event);
        ("name", `String keeper_name);
        ("ts_unix", `Float (Time_compat.now ()));
      ]
    in
    let fields =
      match connector with
      | None -> fields
      | Some connector -> fields @ [ ("connector", `String connector) ]
    in
    let fields =
      match sanitize_opt server_name with
      | None -> fields
      | Some name -> fields @ [ ("server_name", `String name) ]
    in
    let fields =
      match sanitize_opt channel_name with
      | None -> fields
      | Some name -> fields @ [ ("channel_name", `String name) ]
    in
    let fields =
      match audio with
      | None -> fields
      | Some clip -> fields @ [ ("audio", `Assoc (audio_clip_to_json clip)) ]
    in
    Option.iter
      (fun about -> Sse.broadcast ~about (`Assoc fields))
      (Keeper_event_topic.of_keeper_name keeper_name))
;;

let operation_event_to_json ~keeper_name ~operation_id ~position ~event =
  let position_fields =
    Option.fold ~none:[] ~some:Chat_frame_position.to_observer_fields position
  in
  `Assoc
    ([ "type", `String chat_operation_event
     ; "name", `String keeper_name
     ; "operation_id", `String operation_id
     ; "ag_ui_event", Ag_ui.event_to_json event
     ; "ts_unix", `Float (Time_compat.now ())
     ]
     @ position_fields)
;;

let operation_event ~keeper_name ~operation_id ~position ~event =
  Sse_announcement.send ~event:chat_operation_event ~keeper_name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (operation_event_to_json ~keeper_name ~operation_id ~position ~event))
      (Keeper_event_topic.of_keeper_name keeper_name))
;;
