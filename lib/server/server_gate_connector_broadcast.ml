let announce connector_id =
  Sse_announcement.send ~event:Gate_connector_changed_event.event_type (fun () ->
    Sse.broadcast_to ~about:Sse_about.Workspace Sse.Observers
      (Gate_connector_changed_event.json ~connector:connector_id ~ts_unix:(Time_compat.now ())))
;;

let install ~sw =
  let wake = Change_signal.create () in
  let pending_mu = Stdlib.Mutex.create () in
  let pending : (string, unit) Hashtbl.t = Hashtbl.create 4 in
  let observer ~connector_id =
    Stdlib.Mutex.protect pending_mu (fun () ->
      Hashtbl.replace pending connector_id ());
    Change_signal.announce wake
  in
  let take_pending () =
    Stdlib.Mutex.protect pending_mu (fun () ->
      let connectors = Hashtbl.fold (fun connector () acc -> connector :: acc) pending [] in
      Hashtbl.reset pending;
      connectors)
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      Change_signal.await wake;
      List.iter announce (take_pending ());
      loop ()
    in
    loop ());
  Gate_connector_announce.install observer
;;
