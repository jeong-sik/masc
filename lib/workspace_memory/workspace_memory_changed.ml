let subscribers : (directory:string -> unit) Subscriber_list.t =
  Subscriber_list.create ()

let subscribe callback = Subscriber_list.add subscribers callback

let written ~directory =
  Subscriber_list.notify subscribers ~name:"workspace memory writes" (fun callback ->
    callback ~directory)
;;
