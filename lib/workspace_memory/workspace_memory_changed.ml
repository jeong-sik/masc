let subscribers : (directory:string -> unit) Subscriber_list.t =
  Subscriber_list.create ()

let subscribe callback = Subscriber_list.add subscribers callback

let written ~directory =
  List.iter (fun callback ->
    match callback ~directory with
    | () -> ()
    | exception exn ->
        (* This is a non-yielding after-write notification. A subscriber's
           cancellation must not replace a commit outcome owned elsewhere;
           the writer's next suspension still observes its cancellation. *)
        (match Log.Server.warn "workspace memory change subscriber failed: %s"
          (Printexc.exn_slot_name exn) with
         | () -> ()
         | exception _ -> ())) (Subscriber_list.current subscribers)
;;
