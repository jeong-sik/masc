let announce () =
  match
    Sse.broadcast_to ~about:Sse_about.Workspace Sse.Observers
      (Runtime_config_changed_event.json ~ts_unix:(Time_compat.now ()))
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "site", Runtime_config_changed_event.event_type ]
      ();
    Log.Server.warn "server_runtime_config_broadcast: %s failed: %s"
      Runtime_config_changed_event.event_type (Printexc.to_string exn)
;;

let logged ~failed ~otherwise work =
  match work () with
  | value -> value
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Server.error "%s: %s" failed (Printexc.to_string exn);
    otherwise
;;

let interval_sec = Env_config_keeper.KeeperKeepalive.interval_sec

(* The time between a Keeper's own wakes before the save, when the saved values
   are now in force. *)
let apply_saved ~base_path =
  let failed = "saved runtime.toml values are not in force" in
  logged ~failed ~otherwise:None (fun () ->
    let previous_interval_s = interval_sec () in
    match Keeper_runtime_config.apply_saved ~base_path with
    | Ok () -> Some previous_interval_s
    | Error failure ->
      Log.Server.error "%s: %s" failed (Keeper_runtime_config.load_failure_to_string failure);
      None)
;;

let wake_sleepers ~base_path previous_interval_s =
  logged ~failed:"Keepers asleep on a longer interval were not woken" ~otherwise:() (fun () ->
    Server_keeper_cadence.wake_sleepers_if_shorter
      ~base_path
      ~previous_interval_s
      ~new_interval_s:(interval_sec ()))
;;

let install ~sw ~base_path =
  let revision = Runtime.config_text_revision () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec watch ~after =
      let revision = Runtime.await_config_text_change ~after in
      (* Applied before the readers are told, so a screen that reads again finds
         the values that now hold. Woken after, because a wake waits for each
         Keeper's lifecycle lock. *)
      let previous_interval_s = apply_saved ~base_path in
      announce ();
      Option.iter (wake_sleepers ~base_path) previous_interval_s;
      watch ~after:revision
    in
    watch ~after:revision)
;;
