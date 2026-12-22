(** Recent agent outcomes and the provider readings available at each
    outcome. The caller supplies the public labels. [Runtime_agent] applies
    boundary redaction before recording. A mutex protects bounded per-label
    windows across domains. Observer callbacks run outside the mutex. *)

type status =
  | Success
  | Error of { transient : bool }
  | Cancelled of { reason : string }

type throughput = Llm_provider.Types.throughput =
  | Native_decode of float
  | Timed_decode of float
  | Request_average of float

type sample = {
  provider_id : string;
  model_id : string;
  ttfb_ms : float option;
  total_duration_ms : float option;
  run_duration_ms : float option;
  serialization_ms : float option;
  usage_reported : bool;
  input_tokens : int option;
  output_tokens : int option;
  throughput : throughput option;
  cost_usd : float option;
  cache_hit : bool option;
  status : status;
  retry_count : int option;
}
(** [ttfb_ms] is the historical name for time to the first response chunk.
    [total_duration_ms] is the duration of the individual provider request.
    [run_duration_ms] covers the enclosing run, which can involve several
    requests, tools and retries. Either interval can be unavailable.

    [throughput] carries its measurement basis. A provider rate takes
    precedence over a matched decode count and interval, followed by the
    average across a complete request. Missing measurements remain [None].
    An observed zero is retained, including a zero token count. *)

val set_broadcast_hook : (about:Sse_about.t -> Yojson.Safe.t -> unit) -> unit

val record : sample -> unit
(** Append a sample, retaining the newest entries per provider label. *)

val sample_of_response :
  provider_id:string ->
  model_id:string ->
  ?total_duration_ms:float ->
  ?run_duration_ms:float ->
  ?serialization_ms:float ->
  ?retry_count:int ->
  status:status ->
  Agent_core.Types.api_response ->
  sample
(** [total_duration_ms] overrides the response's request latency when the
    caller measured that same request. The run duration cannot replace it. *)

val record_response :
  provider_id:string ->
  model_id:string ->
  ?total_duration_ms:float ->
  ?run_duration_ms:float ->
  ?serialization_ms:float ->
  ?retry_count:int ->
  status:status ->
  Agent_core.Types.api_response ->
  unit

val recent : ?provider:string -> ?limit:int -> unit -> (sample * float) list
(** Up to [limit] entries, newest timestamp first. The default window is
    50 entries. Filtering matches the supplied label exactly. *)

type distribution = {
  count : int;
  p50_ms : float;
  p95_ms : float;
  p99_ms : float;
}

type summary = {
  sample_count : int;
  first_chunk : distribution option;
  request : distribution option;
  run : distribution option;
  cache_count : int;
  cache_hit_ratio : float option;
  cost_count : int;
  total_cost_usd : float option;
  error_ratio : float option;
  cancelled_count : int;
}
(** Each distribution uses nearest ranks over its own finite nonnegative
    readings. Its count is the denominator. An empty population gives
    [None]. [cache_count] and [cost_count] describe coverage of the hit
    ratio and sum. The error ratio uses all recorded outcomes, including
    cancellations in the denominator. *)

val summary : ?provider:string -> ?limit:int -> unit -> summary

val status_to_yojson : status -> Yojson.Safe.t
val sample_to_yojson : sample -> Yojson.Safe.t
(** Emit [null] for missing observations. A rate and its basis travel together. *)

val valid_throughput : value:Yojson.Safe.t -> basis:Yojson.Safe.t option -> bool
(** The observer also accepts historical samples without a basis field. *)

val clear : ?provider:string -> unit -> unit
