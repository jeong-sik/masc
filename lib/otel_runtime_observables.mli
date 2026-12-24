(** Periodically sampled runtime health surfaces (masc#29023: sampling
    is driven by the store-writer fiber, not the OTLP export tick, so
    the values exist with or without a collector). Covers surfaces with
    no at-source store cell: console-sink writer health (#20684: dropped mirror lines +
    queue depth), keeper transition-audit drain queue depth (#20677), fd
    accounting (open/limit/pressure/in-flight per kind), event-bus
    backpressure (#20676: masc_event_bus_* subscriber depth / drops /
    publish-blocked seconds for the masc_domain and agent_core_runtime buses),
    HTTP pool occupancy (masc_pool_* from Pool_metrics.current_snapshot —
    this IS the pool export wiring), and on-disk telemetry store sizes
    (directory walks cached per store for 60s / 300s / 900s). *)

type store_totals = { bytes : Z.t; files : int }
type partial_reason = Depth_limit | Entry_limit | Scan_read_failed
type unavailable_reason = Not_a_directory | Root_read_failed

type store_read = private
  | Complete of store_totals
  | Partial of store_totals * partial_reason list
  | Missing
  | Unavailable of unavailable_reason

type store_observation =
  { store : string
  ; observed_at : float
  ; read : store_read
  }

val read : names:string list -> Otel_metric_store.metric list * store_observation list
(** Copy named cells and take the matching immutable store observations
    from one publication. Empty stores before the first sample. Each store
    retains the timestamp of its own walk across cache hits. Totals count
    regular-file path entries and their logical byte sizes. *)

val start_store_writer :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  masc_root:string ->
  unit ->
  unit
(** Start the periodic writer. It takes its first sample at once and does not
    make the caller wait for the directory walks. A sample that raises is
    logged, and the next one is taken at its usual time. The Dashboard and the
    OTLP source read the same committed store observations. *)

module For_testing : sig
  val samples : unit -> Otel_metrics.sample list
  (** The runtime metrics written to metric cells. *)

  val store_metrics : unit -> Otel_metrics.sample list
  (** The OTLP projection of the current committed store observations. *)

  val write_samples_to_store :
    ?elapsed:(unit -> float) -> ?wall_time:(unit -> float) ->
    ?masc_bus:Agent_core.Event_bus.t -> masc_root:string -> unit -> int
  (** Same write as the production fiber, with injectable monotonic and wall
      clocks and an optional isolated bus. Returns the number of readings written. *)

  val reset_store_cache : unit -> unit
end
