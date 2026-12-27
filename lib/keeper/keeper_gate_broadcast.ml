let approval_rules_changed_event = "approval_rules_changed"

let approval_rules_changed () =
  Sse_announcement.send ~event:approval_rules_changed_event (fun () ->
    Sse.broadcast ~about:Sse_about.Workspace
      (`Assoc [ "type", `String approval_rules_changed_event ]))
;;
