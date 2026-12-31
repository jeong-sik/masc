(** Http_server_eio — Eio-native HTTP/1.1 server using
    [httpun-eio].

    Conflict-free with [httpun-ws-eio] (no cohttp 6.x dependency).

    This module carries no routes and no handlers: it exposes
    {!config}, the {!request_handler} type, and the
    {!Response} / {!Request} / {!Router}
    building blocks.  Concrete routes, the server accept loop,
    and connection error handling live in the
    [Server_bootstrap_*] facade modules; the [Eio_main] entry
    point (with signal handlers) lives in the executable
    [bin/main_eio.ml] (and sibling [bin/*_eio.ml] binaries).

    Every write goes through {!Http_reqd}, which owns the late-write
    guard.

    @see <https://github.com/anmonteiro/httpun> httpun
    documentation *)

(** {1 Server configuration} *)

(** Concrete record because callers (test fixtures + server
    bootstrap) construct + tweak fields directly. *)
type config =
  { port : int
  ; host : string
  ; listen_backlog : int
  }

(** [make_config ~port ~host] is the listener on [host]:[port]. The caller
    names the address it binds, so neither is read here.
    Each call reads [transport.tcp_listen_backlog], with a minimum of 1. *)
val make_config : port:int -> host:string -> config

(** {1 Request handler type} *)

(** The route handler shape: the parsed request and the handle it is
    answered through ({!Http_reqd.t}), on any transport.  Used by {!Router.t}. *)
type request_handler = Httpun.Request.t -> Http_reqd.t -> unit

(** {1 Response helpers} *)

(** Status / body / streaming response writers over the
    [httpun] streaming API.  Every helper closes the response
    body. *)
module Response : sig
  val with_scoped_headers : (string * string) list -> (unit -> 'a) -> 'a
  (** Bind additional JSON and {!bytes} response headers to this request fiber
      and its children, including conditional JSON 304 replies. A nested scope
      replaces the enclosing scope's list. Other request fibers retain their
      own list. *)

  val scoped_headers : unit -> (string * string) list
  (** Headers admitted for this request, for streaming responses constructed
      directly instead of through {!json} or {!bytes}. *)

  val with_caller_cache_scope : string -> (unit -> 'a) -> 'a
  (** Bind an opaque caller/permission/authz-revision cache isolation scope key
      to this request fiber and its children. When bound, validator-bearing
      responses scope their [ETag] to this key, emit [Cache-Control: private,
      no-cache] (unless the caller already supplied [Cache-Control]), and emit
      [Vary: Cookie, Authorization] (unless already present). *)

  val caller_cache_scope : unit -> string option
  (** The active caller cache isolation scope key on this fiber, or [None] on
      unauthenticated/public requests or outside Eio. *)

  (** JSON response content type used by {!json} and header-order
      regression tests. *)
  val json_content_type : string

  (** Build deterministic content headers around the mandatory
      [content-type] / [content-length] pair.  Optional header segments
      preserve caller order as [before_headers], core headers,
      [after_headers], then [tail_headers]. *)
  val content_headers
    :  ?before_headers:(string * string) list
    -> ?after_headers:(string * string) list
    -> ?tail_headers:(string * string) list
    -> content_type:string
    -> string
    -> Httpun.Headers.t

  (** Plain-text response.  Default status [`OK].  Sets
      [content-type: text/plain; charset=utf-8] +
      [content-length]. *)
  val text : ?status:Httpun.Status.t -> string -> Http_reqd.t -> unit

  (** HTML response.  Default status [`OK].  Caller-supplied
      headers append after [content-type] / [content-length]. *)
  val html
    :  ?status:Httpun.Status.t
    -> ?headers:(string * string) list
    -> string
    -> Http_reqd.t
    -> unit

  (** Arbitrary-content response with caller-supplied [content_type]. Scoped
      headers precede caller headers after [content-type] / [content-length].
      The body is sent unchanged. *)
  val bytes
    :  ?status:Httpun.Status.t
    -> ?headers:(string * string) list
    -> content_type:string
    -> string
    -> Http_reqd.t
    -> unit

  (** {!bytes} for a body its owner keeps past the request
      ({!Http_reqd.respond_with_shared}): on HTTP/2 it takes nothing from the
      response ledger. *)
  val shared
    :  ?status:Httpun.Status.t
    -> ?headers:(string * string) list
    -> content_type:string
    -> Shared_body.t
    -> Http_reqd.t
    -> unit

  (** Empty response.  Default status [`No_content].  Sends no
      content-type header.  It carries [content-length: 0], which
      {!Http_reqd} takes off a 204 (RFC 9110 §8.6) and leaves on every
      other status. *)
  val empty : ?status:Httpun.Status.t -> Http_reqd.t -> unit

  val etag_of_digest : Digest.t -> string
  (** Entity tag derived from an already-computed {!Digest.t}: the start of its
      hex form. A tag only has to distinguish this body from the previous body
      of the same resource, so it is truncated rather than carrying a full
      digest. *)

  val etag_of_body : string -> string
  (** Entity tag for a response body: {!etag_of_digest} of its digest. One
      policy for every response that carries a tag. *)

  val weak_etag_of_digest : Digest.t -> string
  (** Weak ETag value formatted as [W/"<hash>"] derived from an
      already-computed {!Digest.t}. *)

  val weak_etag_value : string -> string
  (** Weak ETag value formatted as [W/"<hash>"] derived from the body string. *)

  val client_tag_matches : etag:string -> client_tag:string -> bool
  (** Shared conditional-request matching for H1 and H2 cached responses.
      [client_tag] is an If-None-Match value: ["*"], or a comma-separated
      list of tags. Comparison is weak (RFC 9110 section 13.1.2): [W/"x"] and
      ["x"] match each other. *)

  val json_revalidate_cache_control : string
  (** Cache policy for unauthenticated JSON carrying a response validator. *)

  val private_json_revalidate_cache_control : string
  (** Cache policy for caller-scoped JSON carrying a response validator
      (["private, no-cache"]). *)

  val effective_json_revalidate_cache_control : ?caller_scope:string -> unit -> string
  (** {!private_json_revalidate_cache_control} when a caller cache scope is
      active (explicitly passed or bound on the current fiber), otherwise
      {!json_revalidate_cache_control}. *)

  val caller_vary_headers : ?caller_scope:string -> unit -> (string * string) list
  (** [[("vary", "Cookie, Authorization")]] when a caller cache scope is active,
      otherwise [[]]. *)

  val scope_etag : ?caller_scope:string -> string -> string
  (** Derives an opaque caller-scoped raw entity tag when a caller cache scope
      is active; returns [etag] unchanged when unauthenticated. *)

  val scope_weak_etag : ?caller_scope:string -> string -> string
  (** Derives a caller-scoped weak entity tag ([W/"..."]) when a caller cache
      scope is active; returns [etag] unchanged when unauthenticated. *)

  val effective_strong_tag_value : ?caller_scope:string -> string -> string
  (** Quoted strong entity tag (["\"<tag>\""]) after applying {!scope_etag}. *)

  val weak_request_holds_tag : ?caller_scope:string -> etag:string -> Httpun.Request.t -> bool
  (** Whether the request's [If-None-Match] matches {!scope_weak_etag} of [etag]
      on a [`GET]/[`HEAD] request. *)

  type json_conditional =
    | Untagged
    | Tagged of string
    | Not_modified of string

  val json_conditional
    :  ?caller_scope:string
    -> ?etag:string
    -> status:Httpun.Status.t
    -> meth:Httpun.Method.t
    -> if_none_match:string option
    -> string
    -> json_conditional
  (** What {!prepare_json} / {!json} will send, decided before any socket work.

      [Untagged] when the response is not a [`OK] answer to [`GET]/[`HEAD]: a
      validator there would invite revalidation of something that should not be
      reused. Otherwise computes the weak tag from [?etag] (or the body), scopes
      it with [?caller_scope] when active, returns [Not_modified] when
      [if_none_match] matches, and [Tagged] otherwise — including when the
      client sent nothing, since it has not claimed to hold a copy.

      Exposed so the exact rule used by {!prepare_json} is testable in full
      without constructing an [Http_reqd.t]. *)

  val prepare_json
    :  ?status:Httpun.Status.t
    -> ?compress:bool
    -> ?extra_headers:(string * string) list
    -> ?caller_scope:string
    -> request:Httpun.Request.t
    -> ?etag:string
    -> string
    -> Httpun.Response.t * string
  (** Prepare the same conditional, compressed JSON response for transports
      which write it themselves. The caller owns timeout-envelope status
      selection and must write the returned body before closing its stream. *)

  (** JSON response with optional negotiated zstd or gzip compression.
      Default status [`OK]. Compression from an Eio fiber runs on the shared
      CPU pool when available; bodies below the codec minimum, identity
      responses and matching validators do not submit work. Socket writes remain on the
      caller fiber. Without a pool or outside Eio, compression runs inline.

      A [`OK] response to a GET or HEAD also carries a weak [ETag] over the
      uncompressed body and [Cache-Control: no-cache], and answers
      [`Not_modified] when the request's [If-None-Match] matches. The tag is
      weak because the same JSON is served under several content encodings,
      which are encodings of one payload rather than several payloads.

      A client that sends no [If-None-Match] is unaffected — it has not
      claimed to hold a copy, so it always receives the body. Responses that
      are not [`OK], and responses to unsafe methods, carry no tag. *)
  val json
    :  ?status:Httpun.Status.t
    -> ?compress:bool
    -> ?extra_headers:(string * string) list
    -> ?request:Httpun.Request.t
    -> ?etag:string
    -> string
    -> Http_reqd.t
    -> unit

  (** Zero-cost conditional JSON response with a lazy body.
      When the client supplies [If-None-Match] matching [etag], returns
      [`Not_modified] immediately without evaluating the [lazy_body] closure,
      avoiding any JSON string allocation or compression entirely.
      Otherwise evaluates [lazy_body] on the caller, then compresses its
      immutable result on the shared CPU pool as for [json]. *)
  val json_lazy
    :  ?status:Httpun.Status.t
    -> ?compress:bool
    -> ?extra_headers:(string * string) list
    -> ?request:Httpun.Request.t
    -> etag:string
    -> (unit -> string)
    -> Http_reqd.t
    -> unit

  (** Answer one immutable JSON value. Writing it out, its validators and its
      compression are one job of the shared CPU executor, unless the text is
      short ({!Json_text.encode}). The caller's scoped headers and request are
      read before that job, and only the caller fiber writes the socket. *)
  val json_value
    :  ?status:Httpun.Status.t
    -> ?compress:bool
    -> ?extra_headers:(string * string) list
    -> ?request:Httpun.Request.t
    -> Yojson.Safe.t
    -> Http_reqd.t
    -> unit

  (** Run the work and encode its answer in one executor job of the work's
      kind. The caller's scoped headers are captured before submitting the job.
      Only the caller fiber writes the resulting response. *)
  val json_value_of_work
    :  ?compress:bool
    -> ?extra_headers:(string * string) list
    -> ?request:Httpun.Request.t
    -> (Httpun.Status.t * Yojson.Safe.t) Pool_work.t
    -> Http_reqd.t
    -> unit

  (** Whether the request's [If-None-Match] names the strong tag
      {!effective_strong_tag_value} (or is ["*"]), compared as
      {!client_tag_matches} does. For a caller that can name the tag before it
      has the body, so a revalidation is answered without producing the body at
      all. Pass [?caller_scope] when invoking inside a worker pool outside the
      request fiber. *)
  val request_holds_tag : ?caller_scope:string -> etag:string -> Httpun.Request.t -> bool

  (** [`Not_modified] carrying the scoped headers and [headers] (validators,
      CORS, [Vary]) and nothing else: no body, no [content-length] and no
      [content-type] (RFC 9110 section 15.4.5). *)
  val not_modified : headers:(string * string) list -> Http_reqd.t -> unit

  (** [`Not_modified] with the strong [ETag] ["\"<etag>\""], the given
      [Cache-Control], any [extra_headers] (such as [Vary]), and no body: the
      answer {!bytes_cached} gives a request that already holds the tag. *)
  val bytes_not_modified :
    ?extra_headers:(string * string) list ->
    etag:string -> cache_control:string -> Http_reqd.t -> unit

  (** A [`OK] body under a strong [ETag] of ["\"<etag>\""], the given
      [Cache-Control], and any [extra_headers] (such as [Vary]), or
      {!bytes_not_modified} when the request already holds that tag
      ({!request_holds_tag}). The body is sent as it is; formats that are
      already compressed gain nothing from a second pass. *)
  val bytes_cached
    :  ?extra_headers:(string * string) list
    -> etag:string
    -> cache_control:string
    -> request:Httpun.Request.t
    -> content_type:string
    -> string
    -> Http_reqd.t
    -> unit

  (** Pinned ["404 Not Found"] body, status [`Not_found]. *)
  val not_found : Http_reqd.t -> unit

  (** Pinned ["405 Method Not Allowed"] body, status
      [`Method_not_allowed], with [allow] as the [Allow] field
      (RFC 9110 §15.5.6). *)
  val method_not_allowed : allow:Httpun.Method.t list -> Http_reqd.t -> unit

  (** [internal_error msg reqd] returns status
      [`Internal_server_error] with body of the form
      [500 Internal Server Error: <msg>] (literal prefix
      concatenated with the caller-supplied message). *)
  val internal_error : string -> Http_reqd.t -> unit
end

(** {1 Request helpers} *)

(** Per-request projections + body readers.  Body size is
    capped at [max_body_bytes]; oversized requests respond
    [`Payload_too_large] before the handler is invoked. *)
module Request : sig

  (** Effective max body size, reading {!Env_config_runtime.Transport.max_body_bytes}
      (TOML [transport.max_body_bytes] with shipped default 20 MiB). Both
      transports read bodies under this ceiling ({!Http_reqd.read_body}). *)
  val max_body_bytes : unit -> int

  (** [too_large_body max_bytes] is the text of the 413 answer given to a
      body over [max_bytes], on either transport. *)
  val too_large_body : int -> string

  type body_read_error = Http_reqd.body_read_error =
    | Too_large of int
    | Internal of exn

  val read_body_async_with_limit :
    Http_reqd.t ->
    max_bytes:int ->
    on_body:(string -> unit) ->
    on_error:(body_read_error -> unit) ->
    unit
  (** Streaming body reader with a caller-owned allocation bound and typed
      error callback. *)

  (** [read_body_async reqd callback] reads the request body
      via [schedule_read] loops; [callback body_str] fires on
      EOF.  413 / 500 errors auto-respond before [callback] is
      invoked. *)
  val read_body_async : Http_reqd.t -> (string -> unit) -> unit

  (** [path request] is the path portion of the URI (everything
      before [?]). *)
  val path : Httpun.Request.t -> string

  (** Convenience: [request.meth]. *)
  val method_ : Httpun.Request.t -> Httpun.Method.t

  (** [header request name] looks up [name] in
      [request.headers]. *)
  val header : Httpun.Request.t -> string -> string option
end

(** {1 Router} *)

(** Path + method router with prefix-match support.  Exact
    matches take precedence over prefix matches (longest prefix
    wins among prefix matches). *)
module Router : sig
  type route_kind = Exact | Prefix

  (** The Gluten protocol-upgrade capability a handle from
      {!Http_reqd.of_gluten} carries.  WebSocket-upgrade routes ({!ws_get})
      need it to drive the post-101 connection; plain routes do not. *)
  type upgrade = Http_reqd.upgrade

  (** A WebSocket route handler. [upgrade] is absent on transports that
      cannot upgrade. The handler can still answer ordinary HTTP discovery;
      an actual upgrade request without the capability must answer 426. *)
  type ws_handler =
    upgrade:upgrade option -> Httpun.Request.t -> Http_reqd.t -> unit

  (** A route either handles the request in-band ([Owner], [Serving]) or
      upgrades the connection to WebSocket ([Ws]).

      The two in-band targets say which domain the handler runs on when
      connections run on another domain than the server's root switch. An
      [Owner] handler runs on the root switch's domain. A [Serving] handler
      runs on its connection's domain, beside every handler of the other
      domain, so all it reaches must be safe to share between domains. When
      connections run on the root switch's domain the two are the same
      place. *)
  type route_target =
    | Owner of request_handler
    | Serving of request_handler
    | Ws of ws_handler

  type route =
    { kind : route_kind
    ; path : string
    ; methods : Httpun.Method.t list
    ; handler : route_target
    ; access : Route_access.t
        (** What the registration says about who may call the route: the kind
            the functor {!Make_typed} was given. *)
    }

  type resolution =
    [ `Matched of route
    | `Method_not_allowed
    | `Not_found
    ]

  (** Indexed dispatch table.  Route registration updates method-specific
      exact path tables and prefix tries at build time, so request dispatch
      does not scan/sort the full endpoint list or perform per-candidate
      method-list membership checks. *)
  type t

  val create : unit -> t
  val route_count : t -> int

  (** Every registration, in the order it was made. The router is one shared
      table: a registration function adds to the router it is given, so an older
      reference to that router sees the registration in [routes], [route_count]
      and {!resolve} alike. A path registered twice has two rows here. *)
  val routes : t -> route list

  (** A router of its own with the routes of this one. A registration that is
      made on either router afterwards is not in the other: not in [routes],
      not in [route_count] and not in {!resolve}. *)
  val copy : t -> t

  (** {2 Typed registration}

      {!Make_typed} is the only way to register a route. It applies the wrapper
      that goes with the kind to the handler and records the kind in the same
      call, so a route cannot declare [Permission] and run a handler that checks
      nothing. The function that takes the access and the handler as separate
      arguments is not exported.

      The functor takes the wrappers as an argument because they live in a
      library above this one. Applying it to wrappers that check nothing is the
      one way around the guarantee; [Server_route] is meant to be its only
      application. *)

  (** The authentication wrappers a typed route can ask for. [state] is whatever
      the wrappers hand to the handler on success. *)
  module type Wrappers = sig
    type state

    val with_ready_read_signed_in
      :  (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    (** [with_ready_read_signed_in] without the credential check: any caller
        reads the route once the server is ready. *)
    val with_ready_read_anyone
      :  (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_read_auth
      :  (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_permission_auth
      :  permission:Masc_domain.permission
      -> (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    (** The [string] handed to the handler is the token id the credential
        resolved to. *)
    val with_token_permission_auth
      :  permission:Masc_domain.permission
      -> (state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_private_token_permission_auth
      :  permission:Masc_domain.permission
      -> (state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_tool_auth
      :  tool_name:string
      -> (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    (** The [string] handed to the handler is the principal that authorised the
        tool call. *)
    val with_tool_actor_auth
      :  tool_name:string
      -> (state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    (** The same check as {!with_tool_actor_auth}. The handler gets the
        principal that authorised the tool call as the gate resolved it, a
        person or a service. *)
    val with_tool_principal_auth
      :  tool_name:string
      -> (state
          -> Authz_types.Principal.t
          -> Authz_types.Pat_binding.t
          -> Httpun.Request.t
          -> Http_reqd.t
          -> unit)
      -> request_handler

    (** Redirects a request that names a loopback alias to the canonical
        loopback host, and hands any other request to the handler. It checks no
        credential. The redirect keeps the admitted authority's scheme and
        port. *)
    val with_canonical_loopback_host : request_handler -> request_handler
  end

  (** HTTP route registration that names the authentication each route needs. *)
  module type Typed = sig
    type state
    type state_handler = state -> Httpun.Request.t -> Http_reqd.t -> unit

    (** The [string] is the token id the credential resolved to. *)
    type token_handler =
      state -> string -> Httpun.Request.t -> Http_reqd.t -> unit

    (** The [string] is the principal that authorised the tool call. *)
    type actor_handler =
      state -> string -> Httpun.Request.t -> Http_reqd.t -> unit

    (** The principal that authorised the tool call, as the gate resolved it,
        and the PAT it came with ([Not_pat] for a session). *)
    type principal_handler =
      state
      -> Authz_types.Principal.t
      -> Authz_types.Pat_binding.t
      -> Httpun.Request.t
      -> Http_reqd.t
      -> unit

    (** The type parameter is the handler the kind wraps. The handler of a kind
        that wraps nothing sees the request itself. *)
    type _ auth =
      | Always_public : request_handler auth
      | Ready_read_signed_in : state_handler auth
          (** Waits for the server and asks for a read credential
              ([Route_access.Ready_read Signed_in]). *)
      | Ready_read_anyone : state_handler auth
          (** Waits for the server and asks for nothing
              ([Route_access.Ready_read Anyone]). *)
      | Ready_read_on_canonical_host :
          { reader : Route_access.reader }
          -> state_handler auth
          (** A ready read behind the canonical-host redirect: a request for a
              loopback alias is redirected before the server's readiness, the
              workspace precondition or the credential is looked at.
              [reader] picks the ready read as the two kinds above do,
              and the route records the same access; only the order of the two
              checks differs. *)
      | Read_auth : state_handler auth
      | Permission : Masc_domain.permission -> state_handler auth
      | Token_permission : Masc_domain.permission -> token_handler auth
      | Private_token_permission : Masc_domain.permission -> token_handler auth
      | Tool : { tool_name : string } -> state_handler auth
      | Tool_actor : { tool_name : string } -> actor_handler auth
      | Tool_principal : { tool_name : string } -> principal_handler auth
          (** The access of [Tool_actor]. The handler gets the principal
              itself, for a route that must know a person from a service. *)
      | Self_authenticated :
          Route_access.self_authenticated_reason
          -> request_handler auth

    (** What a route registered with this kind records. *)
    val access : _ auth -> Route_access.t

    val get : 'h auth -> string -> 'h -> t -> t
    val post : 'h auth -> string -> 'h -> t -> t

    val add
      :  'h auth
      -> path:string
      -> methods:Httpun.Method.t list
      -> 'h
      -> t
      -> t

    (** The prefix functions match any path that starts with the prefix; the
        suffix is available through {!Request.path}. *)
    val prefix_get : 'h auth -> string -> 'h -> t -> t

    val prefix_post : 'h auth -> string -> 'h -> t -> t
    val prefix_put : 'h auth -> string -> 'h -> t -> t
    val prefix_delete : 'h auth -> string -> 'h -> t -> t

    (** Routes whose handler runs on its connection's domain
        ({!route_target}'s [Serving]). The functions above register [Owner]
        routes. *)
    module Serving : sig
      val get : 'h auth -> string -> 'h -> t -> t
    end

    (** A WebSocket-upgrade route. The handler checks the credential before it
        upgrades, so the only kind that applies is [Self_authenticated
        Websocket_upgrade]. *)
    val ws_get : string -> ws_handler -> t -> t
  end

  module Make_typed (W : Wrappers) : Typed with type state = W.state

  (** [resolve routes request] returns [`Matched route] when
      either an exact path+method match exists OR the
      longest prefix match for that method exists.  A HEAD request is
      looked up as a GET: the GET route answers it and {!Http_reqd} sends
      the response without content (RFC 9110 §9.3.2).  Returns
      [`Method_not_allowed] when an exact path exists but no
      route for the request method exists, [`Not_found]
      otherwise.  When a method and an exact path were registered more
      than once the route registered last answers, and among equal
      prefixes the newest does; the registrations they replaced stay in
      {!routes}.  A registration for a method the router does not index
      (HEAD, CONNECT, TRACE or any other) also stays in {!routes} and
      never answers. *)
  val resolve : t -> Httpun.Request.t -> resolution

  val has_access : t -> Httpun.Request.t -> Route_access.t -> bool
  (** The matched route's access. For an unsupported method on an exact path,
      check its registered methods so preflight receives the path's origin checks. *)


  (** [dispatch routes request reqd] wires {!resolve} to the route's
      handler, falling back to {!Response.not_found} /
      {!Response.method_not_allowed} based on the resolution.

      A {!Ws} route receives the optional upgrade capability of [reqd]
      ({!Http_reqd.upgrade}). Its handler distinguishes ordinary discovery
      from an upgrade request and refuses unsupported upgrades explicitly. *)
  val dispatch
    :  t
    -> Httpun.Request.t
    -> Http_reqd.t
    -> unit
end
