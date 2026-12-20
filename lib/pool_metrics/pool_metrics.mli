(** Snapshot accessor for the piaf-backed
    connection pool defined in {!Masc_http_client.Pool}.

    Read-only adapter: snapshots [Pool.stats]; the actual sample emission
    lives in [Otel_runtime_observables], which calls
    {!current_snapshot} on each runtime refresh.  The pool itself is not
    modified; the per-domain pools are observed via
    {!Masc_http_client.all_domain_pools}.

    The published values are gauges. They sum current per-domain pool
    statistics, including creation, reuse and eviction counts. Releasing
    a pool can reduce these totals even if no pool resets its own counts. *)

(** {1 Snapshot accessor} *)

val current_snapshot : unit -> Masc_http_client.Pool.stats option
(** [current_snapshot ()] returns the live pool snapshot via
    {!Masc_http_client.all_domain_pools}.  Returns [None] when no
    pool has been lazy-initialized yet (no HTTP traffic since
    process start). *)

(** {1 Otel_metric_store integration} *)

val register : unit -> unit
(** [register ()] is the explicit bootstrap hook.  Metric registration
    itself happens at module-load time inside {!Otel_metric_store.init}, so
    [register] is idempotent and currently a no-op beyond a one-shot
    snapshot warm-up.  Kept as the public bootstrap API. *)
