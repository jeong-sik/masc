(* Phase 1.2b.2 + 1.4b — TLS+WSS connection for the
   Discord Gateway, driven by the masc-owned ws-direct stack.

   masc still owns the TLS setup (DNS, TCP connect, [Tls_eio.client_of_flow])
   and hands the resulting flow to [Ws_direct_eio.Client], which performs the
   RFC 6455 §4 opening handshake and drives the frame loop. ws-direct speaks a
   plain [Eio.Flow.two_way], so it composes with a TLS flow (which has no fd)
   directly — removing the impedance that made the httpun-ws client unusable
   here (the httpun-ws client constructor wants an fd-backed socket).

   Lifecycle (1.4b, unchanged): the socket, TLS flow, and ws-direct driver
   fibers all live inside a per-session [Eio.Switch] created inside an outer
   fork. [close] resolves a promise, which lets that inner [Switch.run]
   return, which cancels the driver fibers and closes the socket + TLS flow.
   No fiber leaks across reconnect cycles.

   The ws-direct Endpoint reassembles fragments, validates UTF-8, and
   auto-replies to Ping, so the former per-frame opcode handling collapses
   into a typed [inbound] event pushed onto an [Eio.Stream]; [read] is an
   [Eio.Stream.take] translated back into the exceptions the gateway reader
   already handles. *)

module Ws_endpoint = Ws_direct_core.Endpoint
module Ws_wsd = Ws_direct_core.Endpoint.Wsd
module Ws_msg = Ws_direct_core.Connection.Message

(* RNG init is required for both the TLS handshake (ephemeral key exchange)
   and ws-direct's per-frame masking key. *)
let init_rng = Crypto_rng.ensure_default

(** Application-level inbound event delivered to the gateway reader. The
    endpoint auto-replies to Ping, treats Pong observationally, and reassembles
    fragments, so only complete data messages and the peer Close surface. *)
type inbound =
  | Message of string
  | Closed of
      { code : int
      ; reason : string
      }

(* Who notices a connection that went quiet without a Close or a reset.

   A TCP connection whose path is gone still reads as open: when the host's
   address changes, packets from the old address go nowhere, and a socket that
   sends nothing never hears an error. [read] then waits forever.
   - [Ping_every s]: this connection sends an RFC 6455 Ping every [s] seconds.
     §5.5.2 obliges the peer to answer with a Pong, so a live peer always sends
     a frame within one interval. When an interval passes with no frame of any
     kind, [read] fails. A write that fails on a dead path does not say so:
     ws-direct shuts the endpoint down without calling a handler, and later
     Pings are dropped. The silent interval is what reports it.
   - [Protocol_heartbeat]: the protocol above sends its own heartbeat and acts
     on a missing reply (Discord op 1 / op 11), so this connection adds none. *)
type liveness =
  | Ping_every of float
  | Protocol_heartbeat

(* Event carried on the internal bridge stream: the public [inbound] cases
   plus the terminal signals that [read] turns into the exceptions the
   gateway reader already maps ([End_of_file] -> Wss_closed 1006, any other ->
   Wss_closed 1011). [Ev_silent] is a [Ping_every] interval that ended with
   no frame from the peer. *)
type event =
  | Ev_message of string
  | Ev_closed of
      { code : int
      ; reason : string
      }
  | Ev_eof
  | Ev_error of string
  | Ev_silent of { quiet_s : float }

type conn =
  { wsd : Ws_wsd.t
  ; events : event Eio.Stream.t
  ; heard : bool Atomic.t
      (* Set by every frame the peer sends (data, Ping, Pong); cleared by the
         [Ping_every] watcher before each Ping. *)
  ; close : unit -> unit
  ; spawn : (unit -> unit) -> unit
      (* Fork [f] on this connection's session switch, so it is cancelled when
         [close] tears the connection down. The gateway runs its reader through
         this so the reader's lifetime is the connection's, not the gateway's:
         a per-connection close cancels the reader (its blocking read raises
         [Cancelled]) instead of leaking it on the outer switch. *)
  }

(* RFC 6455 §7.4: a Close frame with no body maps to status code 1005
   ("no status received"). The endpoint surfaces that as [code = None]. *)
let close_code_no_status = 1005

(* Bounded so a slow consumer applies TCP backpressure (the reader fiber
   blocks in [on_message] -> the socket stops being drained) rather than
   buffering inbound frames without limit. The gateway reader drains promptly. *)
let inbound_capacity = 64

(* Process-wide cache. [Ca_certs.authenticator] loads the system trust
   store on every call (macOS: one `security find-certificate` subprocess
   per keychain plus a full PEM parse of the anchor set), and this runs on
   every gateway (re)connect. The first successful config is reused for
   the process lifetime; certificate validity is still evaluated per
   handshake via the authenticator's clock closure. Failures are not
   cached — the next reconnect retries the load. *)
let cached_client_tls_config : Tls.Config.client option Atomic.t = Atomic.make None

let client_tls_config () =
  match Atomic.get cached_client_tls_config with
  | Some cfg -> cfg
  | None ->
    (match Ca_certs.authenticator () with
     | Error (`Msg m) -> failwith ("discord_wss_connection: ca-certs: " ^ m)
     | Ok authenticator ->
       (match Tls.Config.client ~authenticator ~ciphers:Tls_ciphers.preferred () with
        | Error (`Msg m) -> failwith ("discord_wss_connection: Tls.Config.client: " ^ m)
        | Ok cfg ->
          Atomic.set cached_client_tls_config (Some cfg);
          cfg))
;;

let host_domain host =
  match Domain_name.of_string host with
  | Error _ -> None
  | Ok dn ->
    (match Domain_name.host dn with
     | Error _ -> None
     | Ok h -> Some h)
;;

let resource_of_uri uri =
  let path =
    match Uri.path uri with
    | "" -> "/"
    | p -> p
  in
  match Uri.verbatim_query uri with
  | None -> path
  | Some q -> path ^ "?" ^ q
;;

(* Translate the next bridge event into the public [inbound], raising the same
   exceptions the gateway reader already handles. Exposed for unit tests. *)
let read_event = function
  | Ev_message s -> Message s
  | Ev_closed { code; reason } -> Closed { code; reason }
  | Ev_eof -> raise End_of_file
  | Ev_error msg -> failwith msg
  | Ev_silent { quiet_s } ->
    failwith (Printf.sprintf "no frame from the peer within %gs of a ping" quiet_s)
;;

(* Map one endpoint message to a bridge event. Discord with compress=false
   sends only Text on application frames; a Binary frame is unexpected and the
   gateway FSM has no use for it, so it is dropped (the prior websocket-based
   path ignored Binary the same way). Exposed for unit tests. *)
let message_to_event (m : Ws_msg.t) =
  match m.Ws_msg.kind with
  | Ws_msg.Text -> Some (Ev_message (Bigstringaf.to_string m.Ws_msg.payload))
  | Ws_msg.Binary -> None
;;

let close_to_event ~code ~reason =
  (* RFC 6455 §7.1.5 — a Close frame carrying no status code maps to 1005
     (close_code_no_status, "No Status Received"), a protocol-defined sentinel
     for an absent code. DET-OK: not a permissive default on unknown input. *)
  Ev_closed { code = Option.value code ~default:close_code_no_status; reason }
;;

(* Builds the session-local resources (socket, TLS flow, ws-direct driver
   fibers) on the given inner switch. Returns the writer descriptor and the
   inbound event stream; [close] is wired by the outer [connect] via the
   promise pair. *)
let connect_timeout_s = 15.0
let max_per_address_connect_timeout_s = 5.0
let min_per_address_connect_timeout_s = 1.0

let per_address_timeout_s addresses =
  match List.length addresses with
  | 0 | 1 -> connect_timeout_s
  | count ->
    Float.max min_per_address_connect_timeout_s
      (Float.min max_per_address_connect_timeout_s
         (connect_timeout_s /. float_of_int count))
;;

let connect_first_address ~clock ~sw ~net ~host addresses =
  let attempt_timeout_s = per_address_timeout_s addresses in
  let rec loop last_err = function
    | [] ->
      (match last_err with
       | Some exn -> raise exn
       | None ->
         failwith ("discord_wss_connection: getaddrinfo returned no result for " ^ host))
    | addr :: rest ->
      let connect () = Eio.Net.connect ~sw net addr in
      let attempt () =
        match rest with
        | [] -> connect ()
        | _ :: _ ->
          Eio.Time.with_timeout_exn clock attempt_timeout_s connect
      in
      (match attempt () with
       | socket -> socket
       | exception (Eio.Cancel.Cancelled _ as e) -> raise e
       | exception exn -> loop (Some exn) rest)
  in
  loop None addresses
;;

let build_session ~heard ~sw ~env ~url =
  let uri = Uri.of_string url in
  (match Uri.scheme uri with
   | Some "wss" -> ()
   | Some other ->
     failwith ("discord_wss_connection: only wss supported, got: " ^ other)
   | None -> failwith "discord_wss_connection: url has no scheme");
  let host =
    match Uri.host uri with
    | Some h -> h
    | None -> failwith "discord_wss_connection: url has no host"
  in
  let port = Option.value (Uri.port uri) ~default:443 in
  let resource = resource_of_uri uri in
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let events = Eio.Stream.create inbound_capacity in
  let builder (_wsd : Ws_wsd.t) =
    let hear () = Atomic.set heard true in
    Ws_endpoint.handlers
      ~on_message:(fun (m : Ws_msg.t) ->
        hear ();
        match message_to_event m with
        | Some ev -> Eio.Stream.add events ev
        | None -> ())
      ~on_ping:(fun _ -> hear ())
      ~on_pong:(fun _ -> hear ())
      ~on_close:(fun ~code ~reason -> Eio.Stream.add events (close_to_event ~code ~reason))
      ~on_error:(fun msg -> Eio.Stream.add events (Ev_error msg))
      ~on_eof:(fun () -> Eio.Stream.add events Ev_eof)
      ()
  in
  let wsd =
    Eio.Time.with_timeout_exn clock connect_timeout_s (fun () ->
      let addresses =
        Eio.Net.getaddrinfo_stream net host ~service:(string_of_int port)
      in
      let socket = connect_first_address ~clock ~sw ~net ~host addresses in
      let tls_cfg = client_tls_config () in
      let host_dn = host_domain host in
      let flow = Tls_eio.client_of_flow tls_cfg ?host:host_dn socket in
      Ws_direct_eio.Client.connect ~sw ~clock ~host ~resource flow builder)
  in
  wsd, events
;;

(* Raised inside the session fiber to turn the session switch off on [close].
   An Eio switch cancels its forked fibers only when it FAILS (or its run-body
   raises) — a plain return just WAITS for them. So [close] cannot be a normal
   return: the driver and reader would block forever and the switch would hang
   waiting for them. Failing the switch with this cancels them, and the fork's
   handler swallows it (a requested close is not an error). *)
exception Session_closed

(* Run a connection session on its own switch and expose [spawn] / [close] over
   it. [setup ~sw] builds the wsd + inbound event stream on the session switch;
   whatever it forks there (the ws-direct driver) and whatever a consumer later
   forks via [spawn] is cancelled together when [close] fails the switch.
   Any exception [setup] raises is re-raised in the caller. *)
let run_session ~sw ~heard ~setup =
  let setup_promise, setup_resolver = Eio.Promise.create () in
  let close_signal, close_trigger = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    try
      Eio.Switch.run (fun session_sw ->
        let result =
          try Ok (setup ~sw:session_sw) with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | e -> Error e
        in
        (* Hand the session switch back to the caller alongside the session so
           consumers (the reader) can fork fibers whose lifetime is this
           connection's: closing the connection cancels them. *)
        Eio.Promise.resolve setup_resolver
          (Result.map (fun (wsd, events) -> (wsd, events, session_sw)) result);
        Result.iter
          (fun _ ->
             Eio.Promise.await close_signal;
             (* Cancel the driver + any spawned reader by failing the switch (a
                plain return would only wait for them — see [Session_closed]). *)
             Eio.Switch.fail session_sw Session_closed)
          result)
    with Session_closed -> ());
  match Eio.Promise.await setup_promise with
  | Error e -> raise e
  | Ok (wsd, events, session_sw) ->
    let close () =
      match Eio.Promise.peek close_signal with
      | Some () -> () (* idempotent *)
      | None -> Eio.Promise.resolve close_trigger ()
    in
    let spawn f = Eio.Fiber.fork ~sw:session_sw f in
    { wsd; events; heard; close; spawn }
;;

(* Runs on the connection's session switch, so [close] stops it. It stops
   after the event it adds: the reader that takes it stops reading, and the
   gateway closes this connection when it opens the next one.
   [send_ping] serializes into Faraday, which raises on a closed serializer.
   An exception left to escape this fiber would fail the session switch and,
   through it, the gateway's switch, so it is reported like a driver error. *)
let watch ~clock ~ping_every_s c =
  let rec tick () =
    Atomic.set c.heard false;
    match Ws_wsd.send_ping c.wsd () with
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn -> Eio.Stream.add c.events (Ev_error ("ping not sent: " ^ Printexc.to_string exn))
    | () ->
      Eio.Time.sleep clock ping_every_s;
      if Atomic.get c.heard then tick ()
      else Eio.Stream.add c.events (Ev_silent { quiet_s = ping_every_s })
  in
  c.spawn tick
;;

let apply_liveness ~clock liveness c =
  match liveness with
  | Ping_every ping_every_s -> watch ~clock ~ping_every_s c
  | Protocol_heartbeat -> ()
;;

let connect ~liveness ~sw ~env ~url =
  init_rng ();
  let heard = Atomic.make false in
  let c = run_session ~sw ~heard ~setup:(fun ~sw -> build_session ~heard ~sw ~env ~url) in
  apply_liveness ~clock:(Eio.Stdenv.clock env) liveness c;
  c
;;

let read c = read_event (Eio.Stream.take c.events)
let send_text c s = Ws_wsd.send_text c.wsd s
let close c = c.close ()
let spawn c f = c.spawn f

module For_testing = struct
  type nonrec inbound = inbound =
    | Message of string
    | Closed of
        { code : int
        ; reason : string
        }

  type nonrec event = event =
    | Ev_message of string
    | Ev_closed of
        { code : int
        ; reason : string
        }
    | Ev_eof
    | Ev_error of string
    | Ev_silent of { quiet_s : float }

  let read_event = read_event
  let message_to_event = message_to_event
  let close_to_event = close_to_event
  let close_code_no_status = close_code_no_status
  let client_tls_config = client_tls_config

  (* A connection with a real session switch + spawn/close but no socket: the
     wsd is a bare, never-driven endpoint and the event stream stays empty. For
     testing the reader-lifetime contract (spawn forks on the session switch;
     close cancels it) independent of WS framing. *)
  let make_test_conn ~sw =
    run_session ~sw ~heard:(Atomic.make false) ~setup:(fun ~sw:_ ->
      let ep = Ws_endpoint.create Ws_endpoint.Client (fun _ -> Ws_endpoint.handlers ()) in
      Ws_endpoint.wsd ep, Eio.Stream.create inbound_capacity)
  ;;

  let watch_test_conn ~clock ~liveness c = apply_liveness ~clock liveness c
  let hear c = Atomic.set c.heard true
end
