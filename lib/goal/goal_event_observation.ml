let subscribers : (base_path:string -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe callback = Subscriber_list.add subscribers callback

let attempted ~base_path =
  Subscriber_list.notify subscribers ~name:"goal event writes" (fun callback ->
    callback ~base_path)
;;
