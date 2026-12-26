let announce (base_path, keeper_name) =
  match
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (Keeper_event_queue_changed_event.to_json ~keeper_name))
      (Keeper_event_topic.of_keeper_name keeper_name)
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as e) -> raise e
  | exception exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "site", Keeper_event_queue_changed_event.event_type ]
      ();
    Log.Server.warn "keeper event queue: broadcast %s for %s in %s failed: %s"
      Keeper_event_queue_changed_event.event_type keeper_name base_path
      (Printexc.to_string exn)
;;

(* Both stores call the observer on the writer -- the event queue under the
   Keeper's queue owner lock -- so the observer only records which
   Keeper changed and wakes this fiber. A burst of writes for one Keeper
   is announced once. *)
let install ~sw =
  let wake = Eio.Stream.create 1 in
  let pending_mu = Stdlib.Mutex.create () in
  let pending : (string * string, unit) Hashtbl.t = Hashtbl.create 16 in
  let publish_schedule_change ~base_path =
    Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Scheduled_automation
  in
  let observer ~base_path ~keeper_name =
    Stdlib.Mutex.protect pending_mu (fun () ->
      Hashtbl.replace pending (base_path, keeper_name) ();
      if Eio.Stream.is_empty wake then Eio.Stream.add wake ())
  in
  let take_pending () =
    Stdlib.Mutex.protect pending_mu (fun () ->
      let keys = Hashtbl.fold (fun key () keys -> key :: keys) pending [] in
      Hashtbl.reset pending;
      keys)
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      Eio.Stream.take wake;
      (* A turn of its own for each Keeper: a burst can change them all. *)
      List.iter
        (fun changed ->
           announce changed;
           Eio.Fiber.yield ())
        (take_pending ());
      loop ()
    in
    loop ());
  (* The Inbox re-reads its paginated failure list on a workspace notice;
     unrelated Keeper writes only need the existing Keeper notice. *)
  Keeper_event_queue_persistence.install_state_change_observer
    ~on_scheduled_change:publish_schedule_change observer;
  Keeper_reaction_ledger.install_state_change_observer
    (fun ~base_path ~keeper_name stimulus_kind ->
      observer ~base_path ~keeper_name;
      if stimulus_kind = Keeper_reaction_ledger.Schedule_due then
        publish_schedule_change ~base_path)
;;
