(** RFC 6455 upgrade helpers for the routes that attach a WebSocket on the
    HTTP/1.1 listener.

    Upgrade path: a [Server_route.ws_get] route hands the Gluten [upgrade]
    capability to {!respond_and_drive_upgrade}, which writes the HTTP 101 on
    the httpun reqd and drives the post-101 connection with a ws-direct
    Endpoint through the gluten adapter. *)

module Ws_endpoint = Ws_direct_core.Endpoint
module Ws_wsd = Ws_direct_core.Endpoint.Wsd

(** SHA1 (raw 20-byte digest) for the RFC 6455 §1.3 handshake accept proof. *)
let sha1 s =
  Agent_core_sha1.raw_digest_string s

(* RFC 6455 §1.3 handshake GUID + the Sec-WebSocket-Accept proof. *)
let websocket_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
let sec_websocket_accept key = Base64.encode_string (sha1 (key ^ websocket_guid))

let max_inbound_frame_bytes () =
  Env_config_core.get_int_nonneg ~default:1048576
    "MASC_WS_MAX_INBOUND_FRAME_BYTES"

let max_inbound_message_bytes () =
  Env_config_core.get_int_nonneg ~default:2097152
    "MASC_WS_MAX_INBOUND_MESSAGE_BYTES"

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

(** Perform the HTTP/1.1 -> WebSocket upgrade and drive the resulting
    connection.  Single source of truth for attaching an upgraded
    socket to a ws-direct [Ws_endpoint] (Server role) packaged as a
    [Gluten.impl]: it sends the 101 via [switch_protocols], then hands the
    connection to the Gluten runtime via [drive].  Omitting the [drive] call
    leaves the connection undriven, so inbound frames, protocol pongs
    included, are never read.

    [handler] builds the per-connection handlers from the [Wsd.t]; the IDE
    LSP session supplies its own. *)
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
