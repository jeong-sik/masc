(** Mutex-backed Otel_metric_store metric store.

    This module owns the shared metric table and primitive
    register/update/query operations. [Otel_metric_store] includes this signature
    to keep the public facade stable while the godfile is decomposed. *)

type label = string * string

type metric_type =
  | Counter
  | Gauge
  | Histogram

type metric =
  { name : string
  ; help : string
  ; metric_type : metric_type
  ; mutable value : float
  ; labels : label list
  }

val register_counter : name:string -> help:string -> ?labels:label list -> unit -> unit

(** [declare_counter name] registers the unlabeled 0-cell for [name] and
    returns [name].  Used by metric-name modules
    ([let metric_x = declare_counter "masc_..."]) so every declared counter
    exports 0 from process start instead of staying invisible until its
    first increment — without this, Grafana cannot distinguish "never
    fired" (healthy) from "not wired" (broken).  Counters only; gauges and
    histograms have no honest pre-first-sample value and stay lazy. *)
val declare_counter : string -> string

(** [declare_gauge name] registers the unlabeled zero cell for a gauge whose
    process-start value is truthfully zero, and returns [name]. *)
val declare_gauge : string -> string

(** Canonical companion counter name emitted by {!observe_histogram}. *)
val histogram_count_name : string -> string

(** [declare_histogram name] registers both the zero-valued sum and its
    canonical zero-valued observation counter, then returns [name]. *)
val declare_histogram : string -> string

val register_gauge : name:string -> help:string -> ?labels:label list -> unit -> unit
val register_histogram : name:string -> help:string -> ?labels:label list -> unit -> unit
val inc_counter : string -> ?labels:label list -> ?delta:float -> unit -> unit
val set_gauge : string -> ?labels:label list -> float -> unit
val inc_gauge : string -> ?labels:label list -> ?delta:float -> unit -> unit
val dec_gauge : string -> ?labels:label list -> ?delta:float -> unit -> unit
val register_histogram_buckets : string -> float list -> unit
(** Replace the upper bounds for future observations of this name. Existing
    series and their counts survive replacement. Each observation creates
    zero cells for missed bounds and increments every matching bound, including
    repeated bounds, and the implicit [+Inf] bucket. The bucket name is
    [name ^ "_bucket"] and [("le", bound)] precedes the original labels.
    An empty list keeps just [+Inf]. Before registration there are no buckets. *)

val observe_histogram : string -> ?labels:label list -> float -> unit
(** Record a finite value in the sum, [histogram_count_name name], and any
    registered buckets under one lock. All three names belong to the
    histogram from its first declaration, bucket registration or observation.
    A conflict with the periodic writer leaves the entire family unchanged.
    Label order is significant. Non-finite
    values do not create or change any series. *)

val get_metric_value : string -> ?labels:label list -> unit -> float option
val metric_value_or_zero : string -> ?labels:label list -> unit -> float
val metric_total : string -> float

(** Copy all current metric rows under the store lock. Returned records are
    detached from the mutable store so renderers can format without holding
    the lock. Row order is unspecified. *)
val snapshot : unit -> metric list

(** Copy only the series whose name equals the argument, under the same store
    lock as {!snapshot}. Returned records are detached, including their values;
    an unknown name returns an empty list. Row order is unspecified. *)
val snapshot_named : string -> metric list

val snapshot_names : string list -> metric list
(** Copy the union of the named series under a single lock. Each series
    appears once even if a name is repeated. Unknown names contribute no
    rows. As with {!snapshot_named}, the copies are detached and unordered. *)

val replace_runtime_observations : metric list -> (unit, string) result
(** Replace the periodic runtime writer's entire sample, including its
    freshness stamp, under the same lock as the snapshot readers. Rows are
    copied. Missing series disappear. Process accumulators keep their own
    names and cells. Duplicate series, conflicting kinds, invalid values or
    names already in use by an accumulator leave the prior sample in place. *)
