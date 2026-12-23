type source = Chat_operation | Event_queue | Approval_count | Approval_detail

let source_to_string = function
  | Chat_operation -> "chat_operation"
  | Event_queue -> "event_queue"
  | Approval_count -> "approval_count"
  | Approval_detail -> "approval_detail"
;;

let source_of_string_opt = function
  | "chat_operation" -> Some Chat_operation
  | "event_queue" -> Some Event_queue
  | "approval_count" -> Some Approval_count
  | "approval_detail" -> Some Approval_detail
  | _ -> None
;;

let changed ~keeper_name ~source =
  try
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (`Assoc
            [ "type", `String "keeper_waiting_inventory_changed"
            ; "keeper_name", `String keeper_name
            ; "queue_kind", `String (source_to_string source)
            ; "ts_unix", `Float (Time_compat.now ())
            ]))
      (Keeper_event_topic.of_keeper_name keeper_name)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "keeper", keeper_name; "site", "waiting_inventory_changed" ]
      ();
    Log.Keeper.warn
      "keeper_waiting_inventory_broadcast: changed name=%s failed: %s"
      keeper_name
      (Printexc.to_string exn)
;;
