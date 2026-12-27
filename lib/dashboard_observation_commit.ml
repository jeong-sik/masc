type change =
  | Workspace of {
      base_path : string;
      payload : Sse_event.Types.dashboard_observation_changed_payload;
    }
  | Process of Sse_event.Types.dashboard_observation_topic

let subscribers : (change -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe callback = Subscriber_list.add subscribers callback

let notify change =
  Subscriber_list.notify subscribers ~name:"dashboard commits" (fun callback -> callback change)
;;

let written ~base_path ~scope topic =
  notify (Workspace { base_path; payload = { topic; scope } })
;;

let process_written topic = notify (Process topic)
;;
