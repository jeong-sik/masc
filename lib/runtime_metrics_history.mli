(** The runtime history GraphQL [Query.runtimeMetrics] answers from: every
    Keeper's decision rows and the cost ledger's rows of the last day, per
    executed runtime.

    The rows are kept between reads ({!Model_inference_metrics_kept}), so a
    read after a [runtime_metrics] push reads only the rows written since. Both
    the read and the answer made from its rows are pool jobs. *)

val window_minutes : int
val bucket_minutes : int

val history_now : base_path:string -> float * Model_inference_metrics.runtime_history
(** [(observed_at, history)], read at the live clock. *)

val next_change : base_path:string -> after:float -> float option
(** The earliest instant after [after] when a kept row or cost day file leaves
    the window. [None] when no row is kept. *)
