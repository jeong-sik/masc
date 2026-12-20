(** In-process metric cells, their built-in names and the OTLP source.
    A snapshot has the same row type as {!Otel_metric_store_core}. *)

include module type of struct include Otel_metric_store_core end
include module type of Otel_builtin_metric_names

val otel_sample : metric -> Otel_metrics.sample
(** Project one stored reading with its metric kind and original labels. *)

val register_otel_source_once : unit -> unit
(** Register the process-wide source at most once across domains. *)

val set_tool_schema_stats : count:int -> component_bytes:int -> unit
val record_request : unit -> unit
val record_task_completed : unit -> unit
val record_task_failed : unit -> unit
val record_error : ?error_type:string -> unit -> unit

val init : unit -> unit
(** Install the built-in histogram bounds. Called at module initialization.
    Reinstalling the bounds preserves the accumulated values. *)

val otel_source_registered_for_test : unit -> bool
val otel_samples_for_test : unit -> Otel_metrics.sample list
