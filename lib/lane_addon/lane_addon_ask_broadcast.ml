let asks_changed_event = "lane_addon_asks_changed"

let asks_changed ~declaration_id =
  Sse_announcement.send ~event:asks_changed_event (fun () ->
    Sse.broadcast ~about:Sse_about.Workspace
      (`Assoc [ "type", `String asks_changed_event; "declaration_id", `String declaration_id ]))
;;
