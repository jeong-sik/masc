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

(* Before the readers are told, so a screen that reads again finds the values
   that now hold. *)
let apply_saved ~base_path =
  let interval_sec = Env_config_keeper.KeeperKeepalive.interval_sec in
  try
    let previous_interval_s = interval_sec () in
    match Keeper_runtime_config.apply_saved ~base_path with
    | Ok () ->
      Server_keeper_cadence.wake_sleepers_if_shorter
        ~base_path
        ~previous_interval_s
        ~new_interval_s:(interval_sec ())
    | Error failure ->
      Log.Server.error "saved runtime.toml values are not in force: %s"
        (Keeper_runtime_config.load_failure_to_string failure)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Server.error "saved runtime.toml values are not in force: %s"
      (Printexc.to_string exn)
;;

let install ~sw ~base_path =
  let revision = Runtime.config_text_revision () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec watch ~after =
      let revision = Runtime.await_config_text_change ~after in
      apply_saved ~base_path;
      announce ();
      watch ~after:revision
    in
    watch ~after:revision)
;;
