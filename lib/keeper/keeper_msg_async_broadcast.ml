let requests_changed_event = "keeper_async_requests_changed"

let requests_changed ~keeper_name =
  Sse_announcement.send ~event:requests_changed_event ~keeper_name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast ~about
          (`Assoc [ "type", `String requests_changed_event; "name", `String keeper_name ]))
      (Keeper_event_topic.of_keeper_name keeper_name))
;;
