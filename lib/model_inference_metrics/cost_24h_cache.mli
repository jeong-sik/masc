(** The provider cost of the last 24 hours, as each workspace's cost scan last
    read it.

    The scan can read hundreds of MB the first time, so a reader that shows
    the cost peeks here instead of starting one. Kept apart from the scan's
    own cursor ({!Model_inference_metrics_kept}): a scan that failed stores
    nothing, so it neither wipes the last good cost nor makes it look newer. *)

val peek : base_path:string -> now:float -> float option
(** The last stored cost in USD, without I/O. [None] when none is stored, when
    it is older than {!Model_inference_metrics_kept.max_cached_staleness_s}, or
    when {!Model_inference_metrics.fleet_cost_usd} was unknown. *)

val store : base_path:string -> now:float -> float option -> unit
(** Keep what a scan at [now] read. An entry read later than [now] stays. *)
