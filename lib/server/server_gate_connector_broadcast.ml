let announce connector_id =
  match
    Sse.broadcast_to ~about:Sse_about.Workspace Sse.Observers
      (Gate_connector_changed_event.json ~connector:connector_id ~ts_unix:(Time_compat.now ()))
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as e) -> raise e
  | exception exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "site", Gate_connector_changed_event.event_type ]
      ();
    Log.Server.warn "gate connector: broadcast %s for %s failed: %s"
      Gate_connector_changed_event.event_type
      connector_id (Printexc.to_string exn)
;;

let install ~sw =
  let wake = Eio.Stream.create 1 in
  let pending_mu = Stdlib.Mutex.create () in
  let pending : (string, unit) Hashtbl.t = Hashtbl.create 4 in
  let observer ~connector_id =
    Stdlib.Mutex.protect pending_mu (fun () ->
      Hashtbl.replace pending connector_id ();
      if Eio.Stream.is_empty wake then Eio.Stream.add wake ())
  in
  let take_pending () =
    Stdlib.Mutex.protect pending_mu (fun () ->
      let connectors = Hashtbl.fold (fun connector () acc -> connector :: acc) pending [] in
      Hashtbl.reset pending;
      connectors)
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      Eio.Stream.take wake;
      List.iter announce (take_pending ());
      loop ()
    in
    loop ());
  Gate_connector_announce.install observer
;;
