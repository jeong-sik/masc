(** A connection to a provider: opening it with TLS, parking it for the next request, and telling a peer's close from a failure. *)

(** [true] only when the transport itself named the peer's close: an
    [ECONNRESET] or [EPIPE] raised directly or carried by
    [Eio.Net.Connection_reset] or an Eio backend error. A reset whose backend
    error is not an errno is [false], and so is every other exception. tls-eio's
    [Tls_socket_closed] is one such backend error: [tls_eio.mli] does not export
    it, so it cannot be named. A request is counted as not delivered
    ({!cache_close_counts}) only when a write call raised an exception for
    which this is [true]. *)
val transport_named_peer_close : exn -> bool

(** {1 Connection cache} *)

(** Opaque reusable connection cache.

    A cache holds idle Eio transport connections keyed by origin
    [(scheme, host, port)]. It is bound to the [sw] passed to
    {!create_cache}; all cached connections are closed when that switch is
    released. An eviction fiber on that switch closes entries idle longer
    than [idle_ttl_seconds] on the monotonic clock given to
    {!create_cache}.

    @since 0.208.0 *)
type cache

(** Connections a request ended with a [Close] verdict, by
    {!Reuse_verdict.close_reason}. A connection closed because its origin
    already held [max_idle_per_host] idle connections is not counted. *)
type cache_close_counts = Http_client_cache.close_counts =
  { request_failed : int
  ; request_not_delivered : int
  ; not_persistent : int
  ; body_not_drained : int
  ; transport_ended : int
  }

(** Statistics snapshot for observability. [closed_after_reuse] counts the
    part of [closed_total] whose connection had been parked before, so a
    reused connection's failures can be told from a new one's. *)
type cache_stats = Http_client_cache.stats =
  { idle_per_host : (string * int) list
  ; total_idle : int
  ; reuse_count_total : int
  ; create_count_total : int
  ; closed_total : cache_close_counts
  ; closed_after_reuse : cache_close_counts
  }

(** Create a connection cache.

    [max_idle_per_host] caps the number of idle connections kept per origin.
    [idle_ttl_seconds] is the longest a connection a request takes may have
    sat idle, measured on [mono_clock]; an older one is closed instead. The
    eviction fiber wakes every half TTL on [mono_clock]. A wall clock step
    does not change a connection's age.

    [tls_config] is the TLS client configuration for every https connection
    this cache opens; without it they use {!Api_common.tls_client_config}, the
    system trust store. It is the cache's, not a request's, because a parked
    connection was checked under it and a later request must not inherit a
    connection checked under another one. A request that passes no cache
    always uses the system trust store.

    @raise Invalid_argument if [max_idle_per_host < 1], or if
    [idle_ttl_seconds] is under 1 ns, not finite, or 2{^53} ns or longer.

    @since 0.208.0 *)
val create_cache
  :  sw:Eio.Switch.t
  -> mono_clock:_ Eio.Time.Mono.t
  -> ?max_idle_per_host:int
  -> ?idle_ttl_seconds:float
  -> ?tls_config:Tls.Config.client
  -> unit
  -> cache

(** Snapshot of current cache statistics. *)
val cache_stats : cache -> cache_stats

(** [with_new_connections f] runs [f]. Each request made in it, by this fiber
    or one it forks, goes out on a connection opened for it, whatever cache its
    caller holds. The cache keeps its idle connections and parks the new one
    afterwards.

    A request sent again after its connection was lost belongs in here. What
    took that connection, such as a changed network address, has taken the idle
    ones too, and none of them says so until it is used. *)
val with_new_connections : (unit -> 'a) -> 'a

type connection = Http_client_cache.connection

val failure_close_reason : Request_wire.t -> Reuse_verdict.close_reason

val eof_error : exn -> Http_error.http_error

(** What a request over an open connection returns for an exception it raised.
    Network errors the classifier knows are returned. One it does not know is
    the peer's close ({!eof_error}) when [transport_eof_seen] is set, and is
    raised again with its backtrace otherwise. A cancellation is always raised
    again. *)
val request_failure
  :  transport_eof_seen:bool ref
  -> exn
  -> Printexc.raw_backtrace
  -> ('a, Http_error.http_error) result

val tracked_client : wire:Request_wire.t -> [> `Close | `Flow | `R | `Shutdown | `W ] Eio.Flow.source -> Cohttp_eio.Client.t

type held_connection =
  | One_shot of connection
  | Leased of Http_client_cache.lease

val held_flow : held_connection -> connection

val open_connection : cache option -> sw:Eio.Switch.t -> net:[> `Network | `Platform of [> `Generic ] ] Eio__Resource.t -> origin:Http_request_url.validated_uri -> (held_connection, Http_error.http_error) result

val end_connection : held_connection -> Reuse_verdict.t -> unit

val with_client : ?cache:cache -> sw:Eio.Switch.t -> net:[> `Network | `Platform of [> `Generic ] ] Eio__Resource.t -> origin:Http_request_url.validated_uri -> (sw:Eio.Switch.t -> transport_eof_seen:bool ref -> Cohttp_eio.Client.t -> ('a * Reuse_verdict.t, Http_error.http_error) result) -> ('a, Http_error.http_error) result
