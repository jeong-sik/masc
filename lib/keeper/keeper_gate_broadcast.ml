let approval_rules_changed_event = "approval_rules_changed"

let approval_rules_changed () =
  try Sse.broadcast ~about:Sse_about.Workspace (`Assoc [ "type", `String approval_rules_changed_event ]) with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.warn
      "gate: broadcast %s failed: %s"
      approval_rules_changed_event
      (Printexc.to_string exn)
;;
