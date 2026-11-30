(** WebSocket Transport for MASC MCP.

    Provides bidirectional JSON-RPC messaging over WebSocket for
    connections that need full-duplex communication.

    Upgrade path: GET /ws with Connection: Upgrade header.
    Uses ws-direct for the WebSocket protocol on top of httpun:
    the HTTP 101 handshake is written on the httpun reqd, then the post-101
    connection is driven by a ws-direct Endpoint via the gluten adapter.

    Outbound frames: the answers to the client's own requests.

    Inbound messages: JSON-RPC requests are dispatched to the
    same tool dispatcher used by the MCP HTTP transport. *)

module Ws_endpoint = Ws_direct_core.Endpoint
module Ws_wsd = Ws_direct_core.Endpoint.Wsd
module Ws_msg = Ws_direct_core.Connection.Message

(** SHA1 (raw 20-byte digest) for the RFC 6455 §1.3 handshake accept proof. *)
let sha1 s =
  Agent_core_sha1.raw_digest_string s

(* RFC 6455 §1.3 handshake GUID + the Sec-WebSocket-Accept proof. *)
let websocket_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
let sec_websocket_accept key = Base64.encode_string (sha1 (key ^ websocket_guid))

let inbound_message_handler : (string -> string -> unit) Atomic.t =
  Atomic.make (fun session_id _body ->
      Log.Server.warn
        "WS inbound message received before dispatcher registered: session=%s"
        session_id)

let set_inbound_message_handler handler =
  Atomic.set inbound_message_handler handler

let dispatch_inbound_message session_id body =
  Atomic.get inbound_message_handler session_id body

(* Inbound frame reassembly + UTF-8 validation live in the
   ws-direct Connection layer, which delivers complete messages via the
   Endpoint [on_message] handler. The size-cap knobs are fed to
   [Endpoint.create] as [max_message] / [max_frame]. *)

(** A frame for the client. The writer of a connection ([Ws_wsd.t]) has no
    lock and the connection's own fiber reads from it, so only a fiber of the
    connection's domain writes to it: every other fiber queues one of these. *)
type outbound =
  | Text_frame of Bigstringaf.t
  | Ping_frame
  | Close_frame

(** Active WebSocket session state. *)
type ws_session = {
  id: string;
  (** Frames for the client, in the order they were sent, from any domain.
      The connection's fiber takes them ({!serve_outbound}). Once that fiber
      has ended a send is refused, which is how a sender learns the
      connection is gone. *)
  outbound: outbound Domain_mailbox.t;
  closed: bool Atomic.t;
  (** Last time a WebSocket pong frame was received from the client (or the
      time the connection opened, before any pong).  The heartbeat closes the
      session once it has gone [threshold] whole intervals without a pong; a
      client that keeps answering refreshes this and is never closed.  This is
      the single liveness signal — there is no separate tick counter that a
      responsive client could accumulate against (#21509). *)
  last_pong_at: float Atomic.t;
  inbound_dispatches: int Atomic.t;
  outbound_queued: int Atomic.t;
  mcp_auth_token: string option;
  mcp_internal_keeper: bool;
}

(** Registry of active WebSocket sessions. *)
let sessions : (string, ws_session) Hashtbl.t = Hashtbl.create 16
let sessions_mutex = Stdlib.Mutex.create ()

let with_sessions_rw f = Stdlib.Mutex.protect sessions_mutex f

(** Detach a session from the global registry before queueing its close
    frame, so [sessions_mutex] is held only across the table operations. *)
let detach_session_for_close session_id =
  with_sessions_rw (fun () ->
      match Hashtbl.find_opt sessions session_id with
      | None -> None
      | Some session ->
          Atomic.set session.closed true;
          Hashtbl.remove sessions session_id;
          Some session)

(* Refused when the connection's fiber has ended: there is nobody left to
   close. *)
let close_detached_session session =
  ignore (Domain_mailbox.send session.outbound Close_frame : bool)

let update_ws_session_count_metric () =
  Transport_metrics.set_ws_sessions
    (with_sessions_rw (fun () -> Hashtbl.length sessions))

(** Generate a unique session ID. *)
let next_id =
  let counter = Atomic.make 0 in
  fun () ->
    let n = Atomic.fetch_and_add counter 1 in
    Printf.sprintf "ws-%d-%d" (int_of_float (Unix.gettimeofday () *. 1000.0)) n

let log_ws_delivery_dropped ~context session_id =
  Log.Transport.warn "WS %s not delivered for session=%s" context session_id

let max_outbound_frames_per_session = 4096

let new_session ?mcp_auth_token ?(mcp_internal_keeper = false) ~id () =
  (* NDT-OK: session creation stamps wall-clock liveness metadata only;
     protocol output does not depend on it. *)
  let now = Unix.gettimeofday () in
  {
    id;
    outbound = Domain_mailbox.create ();
    closed = Atomic.make false;
    last_pong_at = Atomic.make now;
    inbound_dispatches = Atomic.make 0;
    outbound_queued = Atomic.make 0;
    mcp_auth_token;
    mcp_internal_keeper;
  }

let session_mcp_auth session_id =
  with_sessions_rw (fun () ->
    match Hashtbl.find_opt sessions session_id with
    | None -> None
    | Some s -> Some (s.mcp_auth_token, s.mcp_internal_keeper))

(** [true] once the session was cleaned up or a send to it was refused.
    Safe from any domain. *)
let is_session_closed session = Atomic.get session.closed

(** Record a client pong: refresh [last_pong_at].  Called from the WS frame
    handler on every [Pong] frame; this is the liveness signal the heartbeat
    reads via {!heartbeat_should_close} (#21509). *)
let record_pong session =
  Atomic.set session.last_pong_at (Unix.gettimeofday ())
(* NDT-OK: wall-clock used only for liveness, not deterministic output. *)

(** Send a pre-encoded text payload to a WebSocket client.

    The caller owns the [payload] bigstring and must treat it as immutable after
    passing it here.  ws-direct owns RFC 6455 framing and role-specific
    masking. *)
let send_text_bigstring session payload =
  if is_session_closed session
  then false
  else begin
    let queued_before = Atomic.fetch_and_add session.outbound_queued 1 in
    if queued_before >= max_outbound_frames_per_session
    then begin
      Atomic.decr session.outbound_queued;
      if Atomic.compare_and_set session.closed false true
      then ignore (Domain_mailbox.send session.outbound Close_frame : bool);
      false
    end
    else if Domain_mailbox.send session.outbound (Text_frame payload)
    then begin
      let len = Bigstringaf.length payload in
      Transport_metrics.inc_ws_bytes_sent ~bytes:len;
      Transport_metrics.observe_ws_message_bytes_sent len;
      true
    end
    else begin
      Atomic.decr session.outbound_queued;
      Atomic.set session.closed true;
      false
    end
  end

(** WebSocket text frames must contain valid UTF-8.  A response can include
    tool/provider output bytes that are valid for local persistence but
    invalid as WebSocket text, so repair at the final wire boundary. *)
let websocket_text_payload text =
  Inference_utils.sanitize_text_utf8 text

(** Send a text frame to a WebSocket client. *)
let send_text session text =
  let payload_text = websocket_text_payload text in
  let payload =
    Bigstringaf.of_string payload_text ~off:0 ~len:(String.length payload_text)
  in
  send_text_bigstring session payload

let send_text_checked ~context session text =
  let sent = send_text session text in
  if not sent then log_ws_delivery_dropped ~context session.id;
  sent

let max_inbound_frame_bytes () =
  Env_config_core.get_int_nonneg ~default:1048576
    "MASC_WS_MAX_INBOUND_FRAME_BYTES"

let max_inbound_message_bytes () =
  Env_config_core.get_int_nonneg ~default:2097152
    "MASC_WS_MAX_INBOUND_MESSAGE_BYTES"

let max_inbound_dispatches_per_session () =
  Env_config_core.get_int_nonneg ~default:32
    "MASC_WS_MAX_INBOUND_DISPATCHES_PER_SESSION"

type inbound_dispatch_rejection = {
  reason: string;
  limit: int;
  in_flight: int;
}

type inbound_dispatch_admission =
  | Inbound_dispatch_admitted of ws_session
  | Inbound_dispatch_rejected of inbound_dispatch_rejection
  | Inbound_dispatch_session_gone

let try_begin_inbound_dispatch session_id =
  let session_opt =
    with_sessions_rw (fun () -> Hashtbl.find_opt sessions session_id)
  in
  match session_opt with
  | None -> Inbound_dispatch_session_gone
  | Some session ->
      if Atomic.get session.closed then Inbound_dispatch_session_gone
      else
        let limit = max_inbound_dispatches_per_session () in
        let rec loop () =
          let in_flight = Atomic.get session.inbound_dispatches in
          if limit > 0 && in_flight >= limit then
            Inbound_dispatch_rejected
              { reason = "too_many_inbound_dispatches";
                limit;
                in_flight }
          else if
            Atomic.compare_and_set session.inbound_dispatches in_flight
              (in_flight + 1)
          then Inbound_dispatch_admitted session
          else loop ()
        in
        loop ()

let finish_inbound_dispatch session =
  let rec loop () =
    let in_flight = Atomic.get session.inbound_dispatches in
    let next = if in_flight <= 0 then 0 else in_flight - 1 in
    if not (Atomic.compare_and_set session.inbound_dispatches in_flight next)
    then loop ()
  in
  loop ()

(** Remove a session. *)
let cleanup_session session_id =
  let detached = detach_session_for_close session_id in
  update_ws_session_count_metric ();
  Client_registry_eio.unregister_mcp_session session_id;
  Mcp_server_eio_protocol.clear_resource_subscriptions_for_session session_id;
  match detached with
  | None -> ()
  | Some session ->
    close_detached_session session;
    (* #10875: per-session lifecycle is DEBUG to avoid logging
       amplification during a WS storm (#10701). *)
    Log.Server.debug "WebSocket session %s closed" session_id

(** Number of active WebSocket sessions. *)
let session_count () =
  with_sessions_rw (fun () ->
    Hashtbl.length sessions)

(** Non-blocking session count for fatal paths: the mutex is only ever
    held across short hashtable operations, but a fatal handler must not
    wait on another domain. *)
let try_session_count () =
  if Stdlib.Mutex.try_lock sessions_mutex then
    Fun.protect
      ~finally:(fun () -> Stdlib.Mutex.unlock sessions_mutex)
      (fun () -> Some (Hashtbl.length sessions))
  else None
;;

let heartbeat_interval_s = 30.0

(** Whether the heartbeat should close a session for pong-timeout.  Liveness is
    keyed on the last answered pong, not a per-tick counter: a client that keeps
    answering refreshes [last_pong_at] via {!record_pong} and is therefore never
    closed, fixing the conflation where a responsive client sat one tick from
    closure every interval (#21509).  Closes only after [threshold] whole
    [interval_s] periods with no pong.  [threshold = 0] (or negative) disables
    the guard. *)
let heartbeat_should_close ~now ~last_pong_at ~threshold ~interval_s =
  threshold > 0 && now -. last_pong_at > float_of_int threshold *. interval_s
;;

(** Configurable missed-pong threshold for the /ws upgrade heartbeat.

    A value of [0] disables the pong-timeout guard.  Negative values are
    clamped to [0] so they cannot force immediate closure.  The threshold is
    read once per session at creation time; changes to the environment variable
    affect only new sessions. *)
let missed_pong_threshold () =
  max 0 (Env_setting.Int_knob.get Ws_missed_pong_threshold)

let __test_missed_pong_threshold = missed_pong_threshold

(* Writes the session's frames to [wsd], in the order they were sent. Runs
   on the connection's fiber scope, so the writer is touched from the
   connection's domain only. Ends after the close frame, when the writer has
   closed, or when the connection's scope ends; the session is cleaned up
   then, whichever way the connection went. [false] when no fiber started:
   a cancelled scope starts none, the connection is ending, and nobody would
   take this session's frames. *)
let serve_outbound ~scope session_id session wsd =
  let release_queued = function
    | Text_frame _ -> Atomic.decr session.outbound_queued
    | Ping_frame | Close_frame -> ()
  in
  let write frame =
    if Ws_wsd.is_closed wsd
    then (
      release_queued frame;
      `Finished)
    else (
      match frame with
      | Text_frame payload ->
        Atomic.decr session.outbound_queued;
        Ws_wsd.send_text_bigstring wsd payload;
        `Continue
      | Ping_frame ->
        Ws_wsd.send_ping wsd ();
        `Continue
      | Close_frame ->
        Ws_wsd.send_close wsd ();
        `Finished)
  in
  let serving = ref false in
  Eio.Fiber.fork_daemon ~sw:scope (fun () ->
    serving := true;
    Fun.protect
      ~finally:(fun () -> Eio.Cancel.protect (fun () -> cleanup_session session_id))
      (fun () ->
        Domain_mailbox.serve session.outbound ~handle:write ~unhandled:release_queued);
    `Stop_daemon);
  !serving
;;

(* A daemon of the connection's scope: it stops with the connection. *)
let start_upgrade_heartbeat ~scope ?clock session_id session =
  match clock with
  | Some clock ->
    let threshold = missed_pong_threshold () in
    Eio.Fiber.fork_daemon ~sw:scope (fun () ->
      let rec loop () =
        Eio.Time.sleep clock heartbeat_interval_s;
        if is_session_closed session
        then begin
          cleanup_session session_id;
          `Stop_daemon
        end
        else if
          (* NDT-OK: wall-clock compared for liveness only, not output *)
          heartbeat_should_close
            ~now:(Unix.gettimeofday ())
            ~last_pong_at:(Atomic.get session.last_pong_at)
            ~threshold
            ~interval_s:heartbeat_interval_s
        then begin
          Log.Server.debug
            "[ws-upgrade] session %s pong timeout (no pong in %d intervals); closing"
            session_id
            threshold;
          cleanup_session session_id;
          `Stop_daemon
        end
        else if Domain_mailbox.send session.outbound Ping_frame
        then loop ()
        else begin
          cleanup_session session_id;
          `Stop_daemon
        end
      in
      loop ())
  | None ->
    Log.Server.debug
      "[ws-upgrade] session %s heartbeat disabled (missing clock)"
      session_id

(* ping->pong is automatic in the ws-direct Endpoint, so the former
   [send_upgrade_pong] is gone; [record_pong] still fires from the [on_pong]
   handler to refresh the liveness timestamp. *)

(** Build the MCP-over-WebSocket session handler for a freshly upgraded
    [wsd].  Single source of truth for the MCP WebSocket session
    protocol — session registration, liveness heartbeat, and frame
    opcode handling.  Reached through the
    same-origin HTTP upgrade in [Server_routes_http_routes_frontend].

    [scope] is the connection's own switch: the fiber that writes to [wsd]
    and the heartbeat run under it, on the connection's domain, and end with
    it.

    [on_connection_close] and [on_eof] are observability hooks invoked
    before {!cleanup_session}.  The defaults close the close-frame
    payload and ignore the eof error.  Cleanup runs regardless of the
    hook. *)
let mcp_websocket_handler
    ?mcp_auth_token
    ?(mcp_internal_keeper = false)
    ~scope
    ?clock
    ?(on_close_log = fun ~session_id:_ ~code:_ ~reason:_ -> ())
    ?(on_eof = fun ~session_id:_ -> ())
    ~on_message
    ~origin_label
    (wsd : Ws_wsd.t)
  : Ws_endpoint.handlers =
  let session_id = next_id () in
  let session =
    new_session ?mcp_auth_token ~mcp_internal_keeper ~id:session_id ()
  in
  (* The writer fiber starts first, so a session that is registered always
     has one taking its frames. Were it started after, a start that raised or
     did not happen would leave a registered session whose queue only
     grows. *)
  if serve_outbound ~scope session_id session wsd
  then begin
    with_sessions_rw (fun () -> Hashtbl.replace sessions session_id session);
    Transport_metrics.set_ws_sessions
      (with_sessions_rw (fun () -> Hashtbl.length sessions));
    start_upgrade_heartbeat ~scope ?clock session_id session;
    (* #10875: see cleanup_session — per-session lifecycle is DEBUG to
       avoid logging amplification during WS storm (#10701). *)
    Log.Server.debug "WebSocket session %s connected (%s)" session_id origin_label
  end
  else
    Log.Server.debug
      "WebSocket session %s not started (%s): its connection is ending"
      session_id
      origin_label;
  (* ws-direct reassembles fragments + validates UTF-8 + enforces the
     size caps internally, so [on_message] receives a complete message and a
     protocol/size violation surfaces as [on_close]/[on_error] with the right
     close code — no frame-opcode switch or manual reassembly here. Ping is
     auto-ponged by the Endpoint; [on_pong] only refreshes liveness. *)
  Ws_endpoint.handlers
    ~on_message:(fun (m : Ws_msg.t) ->
      on_message session_id (Bigstringaf.to_string m.Ws_msg.payload))
    ~on_pong:(fun _ -> record_pong session)
    ~on_close:(fun ~code ~reason ->
      on_close_log ~session_id ~code ~reason;
      cleanup_session session_id)
    ~on_error:(fun _reason -> cleanup_session session_id)
    ~on_eof:(fun () ->
      on_eof ~session_id;
      cleanup_session session_id)
    ()

(** Perform the HTTP/1.1 -> WebSocket upgrade and drive the resulting
    connection.  Single source of truth for attaching an upgraded
    socket to a ws-direct [Ws_endpoint] (Server role) packaged as a
    [Gluten.impl] — drop-in for the former [Httpun_ws.Server_connection.t]:
    it sends the 101 via
    [respond_with_upgrade], then hands the connection to the Gluten
    runtime via [upgrade].  Omitting the [upgrade] call leaves the
    connection undriven, so inbound frames — including the client hello
    and protocol pongs — are never read.

    [handler] builds the per-connection [input_handlers] from the
    [Wsd.t]; the MCP session ({!mcp_websocket_handler}) and the IDE LSP
    session each supply their own. *)
(* RFC 6455 §4.2.1 scrutiny after the shared request-entry authority gate: the
   request must be a GET with [Upgrade: websocket], a [Connection] list
   containing "upgrade", a 16-byte base64 [Sec-WebSocket-Key], and
   [Sec-WebSocket-Version: 13].  Host cardinality and syntax are already
   represented by [Server_request_authority.authority] in the request fiber;
   this downstream handshake must not re-read the raw Host field. *)
let ws_upgrade_accept (request : Httpun.Request.t) : (string, string) result =
  let h name = Httpun.Headers.get request.Httpun.Request.headers name in
  let ci_eq a b = String.equal (String.lowercase_ascii a) b in
  let connection_lists_upgrade v =
    List.exists
      (fun tok -> ci_eq (String.trim tok) "upgrade")
      (String.split_on_char ',' v)
  in
  match
    request.Httpun.Request.meth, h "upgrade", h "connection",
    h "sec-websocket-key", h "sec-websocket-version"
  with
  | `GET, Some upgrade, Some connection, Some key, Some "13"
    when ci_eq upgrade "websocket"
         && connection_lists_upgrade connection
         && (try String.length (Base64.decode_exn key) = 16 with _ -> false) ->  (* cancel-guard-ok: guards a pure decode: no Eio cancellation point *)
    Ok (sec_websocket_accept key)
  | _ -> Error "websocket upgrade request did not pass RFC 6455 §4.2.1 scrutiny"

let respond_and_drive_upgrade
    ~(upgrade : Http_reqd.upgrade)
    ~(reqd : Http_reqd.t)
    ~(max_message : int)
    ~(max_frame : int)
    ~(handler : Ws_wsd.t -> Ws_endpoint.handlers)
  : (unit, string) result =
  let request = Http_reqd.request reqd in
  match ws_upgrade_accept request with
  | Error _ as e -> e
  | Ok accept ->
    let headers =
      Httpun.Headers.of_list
        [ "Upgrade", "websocket"
        ; "Connection", "Upgrade"
        ; "Sec-WebSocket-Accept", accept
        ]
    in
    (* Sends the 101 on the reqd, then the callback attaches the post-101
       socket: a ws-direct Endpoint (Server role) packaged as a Gluten.impl,
       drop-in for the former Httpun_ws.Server_connection. *)
    upgrade.Http_reqd.switch_protocols headers (fun () ->
      let endpoint =
        Ws_endpoint.create Ws_endpoint.Server ~max_message ~max_frame handler
      in
      upgrade.Http_reqd.drive (Ws_direct_gluten.impl endpoint));
    Ok ()

(** Handle an HTTP/1.1 [GET /ws] upgrade on the main HTTP origin using
    the shared MCP session protocol.  Requires the Gluten [upgrade]
    capability, threaded from the route via
    {!Server_route.ws_get}.  Returns [Ok ()] on a successful
    101 + drive, [Error msg] on handshake failure.

    @param on_message Callback for incoming text messages.
      Default: ignore. *)
let upgrade_connection
    ?mcp_auth_token
    ?(mcp_internal_keeper = false)
    ?clock
    ?(on_message = fun _session_id _text -> ())
    ~(upgrade : Http_reqd.upgrade)
    (reqd : Http_reqd.t)
  : (unit, string) result =
  match Http_reqd.relay_scope reqd with
  | None -> Error "websocket upgrade needs the scope of its connection"
  | Some scope ->
    respond_and_drive_upgrade ~upgrade ~reqd
      ~max_message:(max_inbound_message_bytes ())
      ~max_frame:(max_inbound_frame_bytes ())
      ~handler:
        (mcp_websocket_handler
           ?mcp_auth_token
           ~mcp_internal_keeper
           ~scope
           ?clock
           ~on_message
           ~origin_label:"same-origin /ws")

(** Outcome of {!send_to_session_result}.  [Sent] is the happy path;
    [Session_gone] is the expected case where the session has already
    been cleaned up by the transport (client disconnect, no real bug);
    [Send_failed] is a real transport-side failure (broken pipe,
    encoding error, write saturation) and is the only signal that
    warrants operator attention.  #10648. *)
type send_outcome =
  | Sent
  | Session_gone
  | Send_failed

(** Structured variant of {!send_to_session}.  Callers that need to
    distinguish the two failure modes should use this; the boolean
    {!send_to_session} stays for callers that only want a happy/sad
    indicator. *)
let send_to_session_result session_id text =
  let session_opt =
    with_sessions_rw (fun () -> Hashtbl.find_opt sessions session_id)
  in
  match session_opt with
  | None -> Session_gone
  | Some session ->
      let sent = send_text_checked ~context:"send-to-session" session text in
      if sent then Sent
      else begin
        cleanup_session session_id;
        Send_failed
      end

(** Close all WebSocket sessions (for graceful shutdown). *)
let close_all () =
  let ids =
    with_sessions_rw (fun () ->
      Hashtbl.fold (fun k _ acc -> k :: acc) sessions [])
  in
  List.iter cleanup_session ids;
  Transport_metrics.set_ws_sessions 0;
  List.length ids
;;

let () = Shutdown_hooks.register_ws_cleanup (fun () -> close_all (), session_count ())
