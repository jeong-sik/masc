(** Server_mcp_transport_http_agui — AG-UI SSE bridge handler.

    Single public entry point: {!handle_ag_ui_events} services
    [GET /ag-ui/events] by binding a per-session SSE stream to the
    MASC event bus, converting each MASC event to the AG-UI SSE wire
    format, and running its drain fiber.

    The internal surface is deliberately narrow.  All helpers
    (`ag_ui_event_of_masc_event`, `sse_stream_headers` re-export) stay
    private so the surface stays auditable. {!For_testing} exposes only the
    pure frame builder, so the wire fixture holds the frame this endpoint
    writes. *)

val handle_ag_ui_events :
  deps:Server_mcp_transport_http_types.deps ->
  may_read:(Sse.About.t -> bool) ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [handle_ag_ui_events ~deps ~may_read request reqd] handles
    [GET /ag-ui/events]. [may_read] is the stream's reader function, used for
    its live deliveries and its replay
    ({!Server_keeper_event_readers.may_read}).

    {1 Lifecycle}

    1. Resolve session id from cookie / headers (generates a fresh id
       when none present — {!Mcp_session.get_or_generate}).
    2. Resolve protocol version from the per-session table.
    3. Read [last-event-id] header (replay anchor).
    4. Run {!check_sse_connect_guard} — on rate-limit reject with
       {!respond_sse_rate_limited} (HTTP 429) and stop.
    5. Register as an {!Sse.Observer} with {!Sse.register} — receives a
       per-client event stream. Its [on_disconnect] is
       {!Server_mcp_transport_http_conn.stop_removed_sse_conn}, so a removal
       or cap eviction closes only this connection.
    6. {!stop_sse_session_before} with the new client id (drops an older
       SSE stream for the same session without re-arming the guard).
    7. Send a synthetic AG-UI [Run_started] prime event so the client
       can observe the connection has settled.
    8. If [last-event-id] was present, replay missed observer events via
       {!Sse.replay_after_for_session}, each converted from its canonical
       typed delivery to the AG-UI wire format. Replay/live overlap is removed
       by exact event id.
    9. Run the drain under the runtime switch: it pulls typed deliveries
       from the per-session stream, converts each original JSON payload to
       the AG-UI wire format, writes to client, and self-terminates on send
       failure. Raw MASC frames never cross this endpoint's wire boundary.
       The response writes the keepalive comment while no delivery comes
       ({!Server_mcp_transport_http_conn.session_idle}).

    {1 Cancellation contract}

    The drain re-raises [Eio.Cancel.Cancelled] so a switch teardown
    propagates immediately.  Any other exception is logged at
    {!Log.Server.error}, and the drain's end stops the connection
    ({!Server_mcp_transport_http_conn.run_sse_pumps}).

    {1 Boot-time fast path}

    If the runtime is unavailable, the handler unregisters this client
    and closes the response with an empty body.

    {1 Keepalive interval}

    {!Server_mcp_transport_http_headers.sse_ping_interval_s}, the
    keepalive interval of every SSE response. Its stall bound,
    {!Server_mcp_transport_http_headers.sse_stalled_after_s}, is three of
    those intervals, and clients count missed keepalives by the same
    value. *)

val handle_presence_events :
  deps:Server_mcp_transport_http_types.deps ->
  may_read:(Sse.About.t -> bool) ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [handle_presence_events ~deps ~may_read request reqd] handles
    [GET /events/presence]. [may_read] is the stream's reader function.

    The stream registers a {!Sse.Presence} session under a namespaced
    session id so the dashboard can keep its durable [/mcp] observer
    stream open while subscribing to live-only presence traffic.
    Presence events are not replayed from {!Sse.replay_after_for_session};
    reconnecting clients receive only future liveness/awareness frames. *)

module For_testing : sig
  val masc_event_of_delivery : Sse.delivery -> Ag_ui.event
  (** The [masc.MASC_EVENT] frame [GET /ag-ui/events] writes for a delivery:
      its payload as the value, stamped with its [emitted_at]. The SSE id is
      the delivery's [event_id] and is not part of the event. *)
end
