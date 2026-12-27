let waits_changed_event = "keeper_tool_approval_waits_changed"
let mode_changed_event = "keeper_tool_approval_mode_changed"

let broadcast ~event ~keeper_name =
  Sse_announcement.send ~event ~keeper_name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast ~about (`Assoc [ "type", `String event; "name", `String keeper_name ]))
      (Keeper_event_topic.of_keeper_name keeper_name))
;;

let waits_changed ~keeper_name = broadcast ~event:waits_changed_event ~keeper_name
let mode_changed ~keeper_name = broadcast ~event:mode_changed_event ~keeper_name
