type change =
  | Workspace of {
      base_path : string;
      payload : Sse_event.Types.dashboard_observation_changed_payload;
    }
  | Process of Sse_event.Types.dashboard_observation_topic

let subscribers : (change -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe callback = Subscriber_list.add subscribers callback

let notify change =
  List.iter (fun callback ->
    match callback change with
    | () -> ()
    | exception exn ->
        (* The write outcome belongs to the store. A subscriber's
           cancellation cannot replace it; the writer's next suspension
           still observes the writer's own cancellation. *)
        (match Log.Server.warn "dashboard commit subscriber failed: %s"
          (Printexc.exn_slot_name exn) with
         | () -> ()
         | exception _ -> ())) (Subscriber_list.current subscribers)
;;

let written ~base_path ~scope topic =
  notify (Workspace { base_path; payload = { topic; scope } })
;;

let process_written topic = notify (Process topic)
;;
