(** Direct model-metric snapshots of [Query.modelsMetrics] and the mounted
    stream. Reads and open streams share a bounded [(base_path, window_minutes)]
    LRU of {!Model_inference_metrics_kept.t} cursors so subsequent queries fold
    only newly appended rows. Each stream still owns its immutable query, typed
    source subscription and semantic deadline, and retains no background fiber
    after closing. *)

val max_window_minutes : int
val max_cached_windows : int
val max_cached_staleness_s : float

type request = {
  window_minutes : int;
  bucket_minutes : int;
}

val request : Httpun.Request.t -> (request, string) result

val request_of_ints :
  window_minutes:int -> bucket_minutes:int -> (request, string) result
(** The bounds {!request} applies to the [window] and [bucket_min] query
    parameters, for a caller that already holds the two integers. *)

val stream_path : string

type frame
(** The bytes a stream sends for one answer, once a stream has asked for them. *)

type snapshot = {
  aggregate : Model_inference_metrics.aggregate;
  next_change_at : float option;
  retry_read : bool;
  frame : frame;
}

val frame_text : snapshot -> string
(** The Server-Sent Event of [aggregate]. It is written once for an answer, on
    a pool worker, and every stream of that answer sends the same text. *)

val read_snapshot :
  base_path:string -> request:request -> now:float ->
  Model_inference_metrics_kept.t ->
  Model_inference_metrics_kept.t * (snapshot, string) result
(** One supplied-time direct reader. Call it on an existing pool lane.
    [retry_read] identifies a failed cost-store read beside a partial snapshot,
    so the stream closes after delivering it and the client retains failed-read
    recovery. Schema diagnostics instead expire at their actual row/day edge.
    Empty windows and empty buckets do not create clock deadlines. *)

val read_cached_snapshot :
  base_path:string -> request:request -> now:float -> (snapshot, string) result
(** Refresh and answer [request] through the bounded shared
    [(base_path, window_minutes)] retained-row LRU. Call it on an existing pool
    lane; atomic CAS state updates touch only the in-memory table, never disk
    I/O. *)

val models_metrics_view :
  base_path:string -> window_minutes:int -> bucket_minutes:int ->
  (Model_inference_metrics.aggregate, string) result
(** The aggregate [Query.modelsMetrics] reads, for the bounds {!request_of_ints}
    accepts. It runs on the executor pool through the shared retained-row
    cursor. *)

type cost_24h_observation =
  { cost_usd : float option
  ; read_failed : bool
  ; next_change_at : float option
  ; cache_was_absent : bool
  }

val observe_cost_24h_usd :
  base_path:string -> now:float -> cost_24h_observation
(** Refresh the 24h provider total cost in USD for [base_path] using the shared
    1440-minute retained-row cursor and return typed retry/deadline metadata.
    When [read_failed] is true, the shared cache entry is left untouched so a
    transient store error neither wipes the last cached cost nor extends its
    staleness TTL. *)

val observe_cost_24h_usd_now :
  ?name:string -> base_path:string -> unit -> float * cost_24h_observation
(** Live-clock counterpart to {!observe_cost_24h_usd}. Coalesces outside the
    executor pool with concurrent live 24h model-metrics and runtime-metrics
    readers and returns [(observed_at, observation)] sampled when the shared
    scan starts. *)

val read_cost_24h_usd :
  base_path:string -> now:float -> float option
(** Refresh or read the 24h provider total cost in USD for [base_path] using
    the shared 1440-minute retained-row cursor. Returns [None] when the store
    is unreadable or no model in the window reported cost (never fabricates
    [0.0]). *)

val is_invalidation : Masc.Sse.external_event -> bool
(** Select the existing typed [Model_metrics] input. Workspace authority is
    admitted by {!Masc.Sse.subscribe_external} before the initial read. *)

val add_routes :
  sw:Eio.Switch.t -> clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Requires the original observation's [Sse_wire.instance_header]. Success
    attests that exact instance; workspace replacement retires the query. *)
