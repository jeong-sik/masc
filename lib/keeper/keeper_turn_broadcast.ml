let changed_event = "keeper_turn_changed"
let succeeded_event = "keeper_turn_succeeded"

let publish ~keeper_name ~event fields =
  (* The write is already committed, often under the caller's lock or in its
     finally block. A cancellation raised here would skip the caller's own
     bookkeeping, so it is reported like any failure; the caller's next
     suspension point still sees it. *)
  match
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (`Assoc
            ([ "type", `String event
             ; "name", `String keeper_name
             ; "ts_unix", `Float (Time_compat.now ())
             ] @ fields)))
      (Keeper_event_topic.of_keeper_name keeper_name)
  with
  | () -> ()
  | exception exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "keeper", keeper_name; "site", event ]
      ();
    Log.Keeper.warn
      "keeper_turn_broadcast: %s name=%s failed: %s"
      event
      keeper_name
      (Printexc.to_string exn)
;;

let changed ~keeper_name =
  publish ~keeper_name ~event:changed_event []
;;

let succeeded ~keeper_name ~elapsed_ms =
  publish ~keeper_name ~event:succeeded_event
    [ "elapsed_ms", `Int elapsed_ms ]
;;
