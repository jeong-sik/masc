let heartbeat_event = "keeper_heartbeat"

let send ~keeper_name ~ts_unix fields =
  Sse_announcement.send ~event:heartbeat_event ~keeper_name (fun () ->
    let json =
      `Assoc
        ([ "type", `String heartbeat_event
         ; "name", `String keeper_name
         ; "ts_unix", `Float ts_unix
         ]
         @ fields)
    in
    Option.iter
      (fun about ->
        Sse.broadcast ~about json;
        Sse.broadcast_presence ~about json)
      (Keeper_event_topic.of_keeper_name keeper_name))
;;
