(** Server_mcp_transport_ws — WebSocket transport for the
    MASC MCP server.  Bidirectional JSON-RPC over WS.

    External surface:
    - {b session record} ({!ws_session}) — concrete; the WS transport test
      builds sessions and reaches the live {!sessions} table.
    - {b inbound size decisions}
      ({!inbound_dispatch_rejection}, {!inbound_dispatch_admission}) --
      renamed from inbound_size_rejection / inbound_size_decision, which this
      line still named.
    - {b send-outcome variant} ({!send_outcome}) — pattern
      matched at [server_runtime_bootstrap] when
      dispatching agent broadcasts.
    - {b session lifecycle}
      ({!new_session}, [cleanup_session], {!close_all},
      {!session_count}, {!sessions}, {!with_sessions_rw},
      [next_id]).
    - {b inbound framing}
      ({!max_inbound_dispatches_per_session},
      {!try_begin_inbound_dispatch},
      {!finish_inbound_dispatch}).
    - {b outbound delivery} ({!send_to_session_result}).

    Internal helpers stay private at this boundary
    ([sha1], [sessions_mutex], [inbound_message_handler],
    [log_ws_delivery_dropped], [send_text_bigstring] /
    [websocket_text_payload] / [send_text] /
    [send_text_checked],
    [detach_session_for_close] / [close_detached_session] /
    [update_ws_session_count_metric]). *)

(** {1 Session record} *)

(* Inbound reassembly + UTF-8 validation live in the ws-direct
   Connection layer, which delivers complete messages to the Endpoint
   [on_message] handler. The [max_inbound_*] size knobs are fed to
   [Endpoint.create]. *)

type outbound
(** A frame queued for the client of one session. *)

type ws_session = {
  id : string;
  outbound : outbound Domain_mailbox.t;
  closed : bool Atomic.t;
  last_pong_at : float Atomic.t;
  inbound_dispatches : int Atomic.t;
  outbound_queued : int Atomic.t;
  mcp_auth_token : string option;
  mcp_internal_keeper : bool;
}
(** Per-WS session state.  Concrete record.

    All cross-domain state is held in [Atomic.t]: the
    connection scalars ([closed], [last_pong_at],
    [inbound_dispatches], [outbound_queued]).  Plain mutable fields would
    race once serving moves to its own domain.  The writer of
    the connection is not in the session: a send from any domain queues a
    frame in [outbound], and a fiber of the connection's own scope writes
    it. *)

(** {1 Send outcome} *)

type send_outcome =
  | Sent
  | Session_gone
  | Send_failed
(** Three-way outcome of {!send_to_session_result}.
    [Sent] is the happy path; [Session_gone] is the
    expected case after the client disconnects;
    [Send_failed] indicates a wire-level failure that
    warrants operator attention (#10648). *)

(** {1 Session registry} *)

val sessions : (string, ws_session) Hashtbl.t
(** Live session table keyed by session id.  Reads /
    writes must be guarded by {!with_sessions_rw}. *)

val with_sessions_rw : (unit -> 'a) -> 'a
(** Runs [f] under the sessions mutex in read/write
    mode.  All mutations to {!sessions} must go through
    this guard. *)

val session_count : unit -> int
(** Current number of live sessions.  Read by the shutdown
    hook, the bootstrap loops, and the read-model
    transport probe. *)

val try_session_count : unit -> int option
(** Like {!session_count} but never blocks: [Some n] when the sessions
    mutex was free, [None] when another domain holds it. For fatal paths
    (the scheduler-EINTR report) that must not hang. *)

val max_outbound_frames_per_session : int
(** Upper bound on queued outbound text frames per WS session before closing
    a slow consumer. *)

val new_session :
  ?mcp_auth_token:string ->
  ?mcp_internal_keeper:bool ->
  id:string ->
  unit ->
  ws_session

val session_mcp_auth : string -> (string option * bool) option
(** Authenticated bearer token and internal-keeper flag captured at [/ws]
    upgrade time for [session_id], or [None] when the session is gone. *)
(** Builds a fresh {!ws_session} with [closed = false].  Caller
    inserts the result into {!sessions} under
    {!with_sessions_rw}. *)

val record_pong : ws_session -> unit
(** Refresh [last_pong_at] on a received pong; the single liveness signal read
    by {!heartbeat_should_close} (#21509). *)

val heartbeat_should_close :
  now:float -> last_pong_at:float -> threshold:int -> interval_s:float -> bool
(** [true] when a session should be closed for pong-timeout: it has gone
    [threshold] whole [interval_s]-second intervals with no pong (i.e.
    [now -. last_pong_at > threshold * interval_s]).  A client that keeps
    answering refreshes [last_pong_at] and is never closed.  [threshold <= 0]
    disables the guard.  Shared by the /ws upgrade heartbeat and the standalone
    heartbeat so liveness is single-source (#21509). *)
(** Refresh [last_pong_at] and reset the missed-pong counter.  Called by the
    WS frame handler on every [Pong] frame. *)

val close_all : unit -> int
(** Closes every live WS session.  Returns the number of
    sessions that were drained.  Used by the shutdown
    hook (timing telemetry) and the WS regression test. *)

(** {1 Inbound framing} *)

type inbound_dispatch_rejection = {
  reason : string;
  limit : int;
  in_flight : int;
}
(** Structured reject reason for per-session inbound dispatch admission. *)

type inbound_dispatch_admission =
  | Inbound_dispatch_admitted of ws_session
  | Inbound_dispatch_rejected of inbound_dispatch_rejection
  | Inbound_dispatch_session_gone
(** Result of attempting to reserve one per-session inbound dispatch slot. *)

val max_inbound_dispatches_per_session : unit -> int
(** Maximum concurrent JSON-RPC dispatch fibers admitted from one WS session.
    [0] disables the admission cap. *)

val try_begin_inbound_dispatch : string -> inbound_dispatch_admission
(** Reserve one inbound dispatch slot for [session_id].  Returns
    {!Inbound_dispatch_session_gone} if the session is already detached. *)

val finish_inbound_dispatch : ws_session -> unit
(** Release a dispatch slot reserved by {!try_begin_inbound_dispatch}. *)

val set_inbound_message_handler : (string -> string -> unit) -> unit
(** Installs the MCP JSON-RPC dispatcher invoked for inbound WebSocket
    text messages.  Bootstrap sets this once it has a live server state. *)

val dispatch_inbound_message : string -> string -> unit
(** Dispatches an inbound WebSocket message through the currently installed
    handler.  Used by both standalone WS and same-origin [/ws] upgrade paths. *)

val sec_websocket_accept : string -> string
(** [sec_websocket_accept key] computes the RFC 6455 §1.3 handshake response
    token: [base64(sha1(key ^ GUID))].  Exposed for the canonical-vector
    regression test (the GUID and base64/sha1 wiring must not drift). *)

val ws_upgrade_accept : Httpun.Request.t -> (string, string) result
(** Validate an HTTP/1.1 -> WebSocket upgrade request (RFC 6455 §4.2.1): [GET],
    [Upgrade: websocket], [Connection] listing [upgrade], [Sec-WebSocket-Version:
    13], and a [Sec-WebSocket-Key] that base64-decodes to exactly 16 bytes.
    Returns the accept token on success.  Authority validation belongs to the
    shared request-entry gate, so this function intentionally does not re-read
    [Host].  Exposed for unit tests. *)

val respond_and_drive_upgrade :
  upgrade:Http_reqd.upgrade ->
  reqd:Http_reqd.t ->
  max_message:int ->
  max_frame:int ->
  handler:(Ws_direct_core.Endpoint.Wsd.t -> Ws_direct_core.Endpoint.handlers) ->
  (unit, string) result
(** Single source of truth for HTTP/1.1 -> WebSocket attachment: validates the
    request (RFC 6455 §4.2.1), writes the 101 on [reqd], then drives the
    post-101 connection by handing a ws-direct Endpoint (Server role, bounded by
    [max_message] / [max_frame]) to the Gluten runtime via [upgrade] as a
    drop-in for the former Httpun_ws.Server_connection. *)

val mcp_websocket_handler :
  ?mcp_auth_token:string ->
  ?mcp_internal_keeper:bool ->
  scope:Eio.Switch.t ->
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  ?on_close_log:(session_id:string -> code:int option -> reason:string -> unit) ->
  ?on_eof:(session_id:string -> unit) ->
  on_message:(string -> string -> unit) ->
  origin_label:string ->
  Ws_direct_core.Endpoint.Wsd.t ->
  Ws_direct_core.Endpoint.handlers
(** The MCP session of one upgraded connection: registers it and answers
    its frames. Call on the connection's fiber.
    [scope] is the connection's own switch. The one fiber that writes to the
    connection runs under it, so a send from another domain reaches the
    client through the connection's domain; when [scope] ends the session is
    cleaned up and later sends answer {!Session_gone}. With [clock], a
    heartbeat under [scope] pings the client and closes the session after a
    configurable number of missed pongs. [on_message] is called on the
    connection's fiber with the session id and each complete text message. *)

val upgrade_connection :
  ?mcp_auth_token:string ->
  ?mcp_internal_keeper:bool ->
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  ?on_message:(string -> string -> unit) ->
  upgrade:Http_reqd.upgrade ->
  Http_reqd.t ->
  (unit, string) result
(** Handles an HTTP/1.1 [GET /ws] upgrade on the main HTTP origin using the
    shared MCP session protocol ([mcp_websocket_handler]) and attachment
    ({!respond_and_drive_upgrade}).  [upgrade] is the Gluten capability
    threaded from the route via {!Server_route.ws_get}.  The session runs
    under the connection's scope ({!Http_reqd.relay_scope}); a handle without
    one is answered [Error]. *)

(** {1 Outbound delivery} *)

val send_to_session_result : string -> string -> send_outcome
(** Sends [text] to the session named by id.  Returns
    {!Sent} / {!Session_gone} / {!Send_failed}. *)

(** {1 Test-only seams (via [module Ws =] alias)}

    [test/test_ws_transport.ml] takes
    [module Ws = Masc.Server_mcp_transport_ws] and
    reaches white-box helpers / state probes through that
    alias.  Pinned here so the test compiles against the
    production .mli; production callers stay confined to
    the public lifecycle / handler family above. *)

val max_inbound_frame_bytes : unit -> int
(** Maximum single inbound WebSocket frame payload size.  [0] disables the
    frame gate. *)

val max_inbound_message_bytes : unit -> int
(** Maximum accumulated inbound WebSocket message size across fragments.
    [0] disables the message gate. *)

val __test_missed_pong_threshold : unit -> int
(** Test-only seam: exposes the configured missed-pong threshold so tests can
    verify default / env-var / clamping behavior. *)
