(** Direct model-metric snapshots shared by REST and mounted native queries.
    REST reads and open streams share a bounded [(base_path, window_minutes)]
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

type snapshot = {
  json : Yojson.Safe.t;
  aggregate : Model_inference_metrics.aggregate;
      (** The value [json] serializes. *)
  next_change_at : float option;
  retry_read : bool;
}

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
    cursor. Unlike the REST route it registers no 24h cost deadline: that
    belongs to the response writer. *)

type rest_snapshot

val read_workspace_rest_snapshot :
  scope:Masc.Mcp_server.workspace_scope -> request:request -> now:float ->
  (rest_snapshot, string) result
(** Read through the shared single-flight cursor. A complete 24h snapshot
    carries its known expiry and captured workspace scope to the response
    writer. *)

val read_workspace_rest_snapshot_now :
  scope:Masc.Mcp_server.workspace_scope -> request:request ->
  (rest_snapshot, string) result
(** Live-clock counterpart to {!read_workspace_rest_snapshot}. Coalesces with
    concurrent live model-metrics and runtime-metrics readers before entering
    the executor pool. *)

val respond_workspace_rest_snapshot :
  state:Masc.Mcp_server.server_state -> now:(unit -> float) ->
  respond:(Yojson.Safe.t -> Http_reqd.acceptance) -> rest_snapshot -> unit
(** Pass the snapshot to [respond]. Once the response writer accepts it,
    register the expiry on its workspace. A response accepted after the warmer
    sampled past its expiry gets a workspace [Model_metrics] notice. *)

type cost_24h_observation =
  { cost_usd : float option
  ; read_failed : bool
  ; next_change_at : float option
  ; cache_was_absent : bool
  }

val peek_cached_cost_24h_usd :
  base_path:string -> now:float -> float option
(** Zero-I/O peek of the most recently computed 24h provider total cost in USD
    for [base_path] from the shared retained-row LRU. Returns [None] when no
    fresh 24h observation is cached or when no model reported cost. *)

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
