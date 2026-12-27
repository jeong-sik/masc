(** Masc_http_client — typed pool front-end for outbound HTTP.

    Every public entry point delegates to a per-domain
    {!Pool.t} (lib/masc_http_client/pool.mli), which owns the
    underlying piaf transport, keep-alive, and TLS context cache.
    Each OCaml Domain (OS thread) gets its own pool instance with
    its own [Eio.Switch], eliminating cross-domain Switch access
    errors.  Callers should reach for [post_sync] / [get_sync] /
    [get_response_sync] for plain status+body access, or import
    {!Pool} directly when they need typed response headers or
    non-default pool configuration. *)

(** {1 Response payload} *)

type response = Pool.response = {
  status : int;
  headers : (string * string) list;
  body : string;
}
(** Structured response returned by {!get_response_sync}. Successful bodies
    are fully read into memory; GET callers can set [max_body_bytes]. *)

val with_scoped_pool :
  sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> (unit -> 'a) -> 'a
(** Run short-lived client work with its own pool. Closes pooled Piaf clients
    before returning, restores the previous domain-local pool, and removes
    its metrics entry. Await child requests before the callback returns. *)

val default_request_timeout_sec : float
(** Shared outbound HTTP request deadline used by connector delivery clients.
    This bounds the full request/response exchange, unlike the pool's separate
    connection-establishment timeout. *)

(** {1 Typed requests} *)

(** Why a request through this module produced no response. *)
type failure =
  | Pool_unavailable
      (** No Eio context was set on this domain, so no pool exists: a
          bootstrap-order bug, not a network fact. *)
  | Request_failed of Pool.request_error

val failure_to_string : failure -> string
(** The text the string helpers below return. *)

(** Whether a failed request may have reached its server. *)
type reach =
  | Not_sent
      (** No byte of the request was written: no pool, a request the pool
          refused, or a connect that failed or was held back. Sending it
          again cannot apply it twice. *)
  | Maybe_sent
      (** The request may have been written and acted on: its window passed,
          or the exchange failed after the connect. *)

val reach_of_failure : failure -> reach

val request :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  ?resolved_addresses:Eio.Net.Ipaddr.v4v6 list ->
  ?path_encoding:[ `Default | `Unreserved ] ->
  method_:Pool.http_method ->
  url:string ->
  headers:(string * string) list ->
  ?body:string ->
  unit ->
  (response, failure) result
(** One buffered request through the domain's pool, with the failure kept as
    a case. Every buffered helper below is this call with [failure] turned
    into text; a caller that says a failure on a screen, or acts on its case,
    calls this instead.

    [path_encoding] defaults to [`Default] for ordinary HTTP requests.
    Use [`Unreserved] to keep punctuation escaped in object path segments.
    The query is sent verbatim in either mode. *)

val request_with_completion :
  completed:response Eio.Promise.u ->
  max_body_bytes:int ->
  method_:Pool.http_method ->
  url:string ->
  headers:(string * string) list ->
  ?body:string ->
  unit ->
  (response, failure) result
(** Like {!request}, with an external deadline and a fresh resolver
    for this attempt. The complete size-checked and decoded response
    reaches [completed] before the body scope closes. Neither a failed
    read nor a partial body resolves it. Cancellation still propagates.
    Inspect the promise after the request unwinds. *)

val forget_connect_failure : url:string -> unit
(** {!Pool.forget_connect_failure} on the pool of the calling domain. *)

val request_stream :
  retention:'body Pool.body_retention ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  idle_timeout_sec:float ->
  ?header_timeout_seconds:float ->
  method_:Pool.http_method ->
  url:string ->
  headers:(string * string) list ->
  ?body:string ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  on_chunk:(string -> unit) ->
  unit ->
  ('body Pool.stream_outcome, failure) result
(** {!request} for a streamed body. {!get_stream} is this call for a GET whose
    body is not kept, with [failure] turned into text. *)

(** {1 Synchronous request helpers}

    All three helpers:
    - Acquire a connection from the per-process {!Pool.t}; keep-alive
      lets repeated requests against the same host reuse the same TCP+TLS
      session.  Connection cleanup is owned by the pool's idle-eviction
      fiber, not the caller switch.
    - Return {!failure_to_string} of the {!request} failure: they are for
      callers that only report a failure as text.
    - When [?clock] {b and} [?timeout_sec > 0.0] are both supplied,
      the request runs under that window, armed once in {!Pool.request}:
      a response that arrived as the window passed is the result; when
      none has, [Error "Pool.request: timeout after %.1fs"]. *)

val post_sync :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  url:string ->
  headers:(string * string) list ->
  body:string ->
  unit ->
  ((int * string), string) result
(** [post_sync ?clock ?timeout_sec ~url ~headers ~body ()] performs
    a [POST url] with [Content-Type] honored from [headers].
    Returns [Ok (status_code, body_string)] on success.
    Connection-level errors (DNS, TLS, I/O) are caught and surfaced
    as [Error _] rather than propagating as exceptions. *)

val post_response_sync :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  url:string ->
  headers:(string * string) list ->
  body:string ->
  unit ->
  (response, string) result
(** [post_response_sync] is {!post_sync} with the response headers kept,
    for a caller that needs one of them -- the MCP transport returns a new
    session's id in [Mcp-Session-Id], not in the body. [max_body_bytes] is
    the receive limit of {!get_response_sync}: an answer over it fails, and
    its connection is closed. The login transport passes it, as a login
    reads a few KiB from its provider. *)

val get_response_sync :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  ?resolved_addresses:Eio.Net.Ipaddr.v4v6 list ->
  url:string ->
  headers:(string * string) list ->
  unit ->
  (response, string) result
(** [get_response_sync ?clock ?timeout_sec ~url ~headers ()] performs
    a [GET url].  Returns [Ok response] with full status / headers /
    body for callers that need to inspect response headers (e.g.
    link-preview redirect handling). [max_body_bytes] is an optional receive
    limit, enforced before appending each body chunk; oversized responses
    fail and their connection is closed. Omission adds no size limit.
    [resolved_addresses] uses the caller-admitted addresses through a fresh,
    nonpooled client as {!Pool.request} specifies, retaining URI Host/TLS. *)

val get_sync :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  url:string ->
  headers:(string * string) list ->
  unit ->
  ((int * string), string) result
(** [get_sync] is {!get_response_sync} with the response headers
    discarded — returns [Ok (status_code, body_string)] for callers
    that only care about status + body. *)

val get_stream :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  idle_timeout_sec:float ->
  url:string ->
  headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  on_chunk:(string -> unit) ->
  unit ->
  (unit Pool.stream_outcome, string) result
(** [get_stream ~clock ~idle_timeout_sec ~url ~headers ~on_chunk ()] is one
    GET whose body is a server-sent event
    stream the caller subscribes to and reads chunk by chunk for as long as it
    delivers. The observer feed at [GET /mcp?sse_kind=observer] is the case.
    [on_chunk] is the body's only reader and the body is not kept, because a
    subscription stays open for hours. There is no total cap:
    [idle_timeout_sec] bounds silence, and [Float.infinity] leaves the idle
    lifetime to the caller. A non-success status comes back [Buffered] with
    [on_chunk] never called. *)

(** {1 Typed pool surface}

    Re-exports [Pool] (lib/masc_http_client/pool.mli) so callers and
    tests can name the typed connection pool without reaching into
    the wrapped module path. Most callers should keep using
    [post_sync] / [get_sync] / [get_response_sync] which delegate
    through the per-domain [Pool.t] internally; direct
    [Pool.request] is reserved for code that needs typed responses
    with header maps or non-default config. *)
module Pool : module type of Pool

(** {1 WWW-Authenticate}

    Re-exports [Www_authenticate] (lib/masc_http_client/www_authenticate.mli):
    a 401's challenges read by the RFC 9110 grammar, for the callers that
    act on what such an answer names. *)
module Www_authenticate : module type of Www_authenticate

val all_domain_pools : unit -> (int * Pool.t) list
(** [all_domain_pools ()] returns all domain-local pools as
    [(domain_id, pool)] pairs.  Used by [Pool_metrics] to aggregate
    counters across all OCaml Domains.  Thread-safe; acquires an
    internal [Stdlib.Mutex] for the duration of the snapshot. *)
