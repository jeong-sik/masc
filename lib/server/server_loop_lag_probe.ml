let interval_s = 1.0

let start ~sw ~clock =
  Server_bootstrap_loops_fiber.fork_logged_fiber
    ~sw
    ~on_error:(Server_bootstrap_loops_fiber.log_server_fiber_crash "eio_loop_lag_probe")
    (fun () ->
      while true do
        let before = Unix.gettimeofday () in
        Eio.Time.sleep clock interval_s;
        Otel_metric_store.set_gauge
          Otel_metric_store.metric_eio_loop_lag_seconds
          (Float.max 0.0 (Unix.gettimeofday () -. before -. interval_s))
      done)
;;
