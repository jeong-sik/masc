(** Heartbeat snapshot persistence, extracted from
    [keeper_heartbeat_loop.ml] (godfile decomp).

    - [maybe_write_heartbeat_snapshot] — TTL-gated wrapper around
      [Keeper_heartbeat_snapshot.write_heartbeat_snapshot]. Writes the
      snapshot iff the configured [~snapshot_interval_sec] has elapsed
      since [!last_snapshot_ts]. Write failures degrade gracefully:
      cancellation re-raises, other [exn] increment
      [masc_keeper_snapshot_write_failures_total] and log ERROR.
      [last_snapshot_ts] is bumped to [now_ts] even on failure to
      avoid retry storms.

    Pure helpers (no callback injection). All references reach
    external modules (Keeper_heartbeat_snapshot, Keeper_keepalive_signal,
    Eio, Otel_metric_store, Keeper_metrics, Log) directly. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

let maybe_write_heartbeat_snapshot
      ~(ctx : _ context)
      ~(meta_current : keeper_meta)
      ~(now_ts : float)
      ~(last_snapshot_ts : float ref)
      ~(snapshot_interval_sec : int)
      ~(stage_timing : Keeper_keepalive_signal.stage_timing)
  : unit
  =
  if now_ts -. !last_snapshot_ts >= float_of_int snapshot_interval_sec
  then (
    (try
       Keeper_heartbeat_snapshot.write_heartbeat_snapshot
         ~ctx
         ~meta_current
         ~now_ts
         ~stage_timing
     with
     | Eio.Cancel.Cancelled _ as e -> raise e
     | exn ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string SnapshotWriteFailures)
         ~labels:[ "keeper", meta_current.name ]
         ();
       Log.Keeper.error "heartbeat snapshot write failed: %s" (Printexc.to_string exn));
    last_snapshot_ts := now_ts)
;;
