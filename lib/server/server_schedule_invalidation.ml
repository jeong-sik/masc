(* The workspace invalidation worker coalesces per base path and names the
   one it drained; the observers it tells are the process's. *)
let publish ~base_path:_ = Sse.broadcast_to_sse_observers ~about:Sse_about.Workspace Schedule_invalidation_event.json

(* The store callback only records work and wakes a switch-owned worker.
   Fanout and disconnect hooks may yield, so they must not run on a schedule
   mutation's completion path. *)
let start ~sw ~mono_clock =
  let enqueue = Server_workspace_invalidation.start ~sw ~mono_clock ~name:"schedules" ~publish in
  Schedule_store.install_change_observer enqueue;
  Eio.Switch.on_release sw (fun () ->
    ignore (Schedule_store.replace_change_observer_if_current
      ~current:enqueue ~replacement:(fun ~base_path:_ -> ())))
;;

(* The runner's holds are not store writes: they live in memory. It runs on
   its own fiber, so it publishes directly. *)
let announce ~base_path =
  try publish ~base_path with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "site", Schedule_invalidation_event.event_type ]
      ();
    Log.Server.warn "schedules: publishing %s for %s failed: %s"
      Schedule_invalidation_event.event_type base_path (Printexc.to_string exn)
;;
