(** Server_websocket_upgrade — RFC 6455 upgrade helpers for the routes that
    attach a WebSocket on the HTTP/1.1 listener, including IDE language
    servers and managed Firecracker terminals. *)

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
    [max_message] / [max_frame]) to the Gluten runtime via [upgrade]. *)

val max_inbound_frame_bytes : unit -> int
(** Maximum single inbound WebSocket frame payload size
    (TOML [transport.ws_max_inbound_frame_bytes]).  [0] disables the frame gate. *)

val max_inbound_message_bytes : unit -> int
(** Maximum accumulated inbound WebSocket message size across fragments
    (TOML [transport.ws_max_inbound_message_bytes]).  [0] disables the message gate. *)
