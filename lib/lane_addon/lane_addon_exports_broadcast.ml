let changed_event = "lane_addon_exports_changed"

let changed () =
  Sse_announcement.send_from_writer ~event:changed_event (fun () ->
    Sse.broadcast_to_sse_observers ~about:Sse_about.Workspace
      (`Assoc [ "type", `String changed_event; "ts_unix", `Float (Time_compat.now ()) ]))
;;
