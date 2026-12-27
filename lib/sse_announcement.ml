let report_failure ~event ?keeper_name exn =
  let keeper = Option.fold ~none:[] ~some:(fun name -> [ "keeper", name ]) keeper_name in
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string SseBroadcastFailures)
    ~labels:(keeper @ [ "site", event ])
    ();
  Log.Server.warn ?keeper_name "broadcast of %s failed: %s" event (Printexc.to_string exn)
;;

let send ~event ?keeper_name broadcast =
  Cancel_safe.observe ~on_exn:(fun exn -> report_failure ~event ?keeper_name exn) broadcast
;;

let send_from_writer ~event ?keeper_name broadcast =
  match broadcast () with
  | () -> ()
  | exception exn -> report_failure ~event ?keeper_name exn
;;
