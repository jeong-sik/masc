(** The chart, totals and failure breakdown are one observation. Both
    transports must account for every failed and deferred call. *)

type activity =
  | Series_idle
  | Series_active of {
      calls : int;
      failures : int;
      deferred : int;
      p95_ms : float;
    }

type bucket = {
  start_unix : float;
  activity : activity;
}

type series = {
  generated_at_unix : float;
  bucket_width : [ `Hour | `Day ];
  utc_offset_min : int;
  buckets : bucket list;
}

type failure_classes = {
  dependency_unavailable : int;
  policy_rejection : int;
  runtime_failure : int;
  workflow_rejection : int;
  operator_cancelled : int;
  unclassified : int;
}

type summary = {
  tool_filter : string option;
  total_calls : int;
  total_failures : int;
  total_deferred : int;
  p50_ms : float option;
  p95_ms : float option;
  failure_classes : failure_classes;
  series : series;
}

val valid_counts : calls:int -> failures:int -> deferred:int -> bool
val check_breakdown : failures:int -> failure_classes -> (failure_classes, string) result
val check_percentiles :
  calls:int -> pooled:bool -> float option -> float option -> (unit, string) result
(** Pooled summaries may have a maximum but no quantiles because the
    individual histograms cannot be recovered from two per-Keeper ranks. *)

val failure_percent : calls:int -> failures:int -> deferred:int -> float option
(** Deferred operations have no final outcome. No settled calls means
    no failure rate. *)

val path : bucket:[ `Hour | `Day ] -> since_hours:int -> ?tool:string -> unit -> string
(** The GraphQL request for fleet or named tool usage. *)

val decode_graphql :
  bucket_width:[ `Hour | `Day ] -> ?tool_filter:string -> Yojson.Safe.t -> (summary, string) result
(** The request supplies the selected width, UTC offset zero and tool name. *)

val decode_stream : Yojson.Safe.t -> (summary, string) result
(** Decode the server's tool metrics stream, including its required total.
    Bucket percentiles cannot reconstruct a period percentile. *)
