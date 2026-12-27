let changed_event = "keeper_turn_changed"
let succeeded_event = "keeper_turn_succeeded"

let publish ~keeper_name ~event fields =
  Sse_announcement.send_from_writer ~event ~keeper_name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (`Assoc
            ([ "type", `String event
             ; "name", `String keeper_name
             ; "ts_unix", `Float (Time_compat.now ())
             ] @ fields)))
      (Keeper_event_topic.of_keeper_name keeper_name))
;;

let changed ~keeper_name =
  publish ~keeper_name ~event:changed_event []
;;

let succeeded ~keeper_name ~elapsed_ms =
  publish ~keeper_name ~event:succeeded_event
    [ "elapsed_ms", `Int elapsed_ms ]
;;
