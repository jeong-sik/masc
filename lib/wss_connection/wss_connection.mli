(** TLS+WSS connection to a server of somebody else, driven by ws-direct.

    masc composes Eio TCP connect + [Tls_eio.client_of_flow] and hands the
    resulting flow to [Ws_direct_eio.Client], which performs the RFC 6455 §4
    opening handshake and drives the frame loop. ws-direct speaks a plain
    [Eio.Flow.two_way], so it composes with a TLS flow (which has no fd)
    directly — removing the impedance that made the [httpun-ws] client
    unusable here (its constructor wants an fd-backed socket).

    The driver fibers live on [sw]; tearing down the switch tears them down.
    Inbound text messages and the peer Close arrive as [inbound] events on an
    internal queue; [read] blocks for the next one.

    System trust store is used for TLS via [Ca_certs.authenticator]. No
    authenticator override is exposed by design — we connect to a few well-known
    hosts (Discord, Slack and the radio's voice service). *)

type conn

(** Application-level inbound event. The endpoint auto-replies to Ping, treats
    Pong observationally, and reassembles fragments, so only complete data
    messages and the peer Close surface. *)
type inbound =
  | Message of string
  | Closed of
      { code : int
      ; reason : string
      }

(** Who notices a connection that went quiet without a Close or a reset, such
    as one left on an address the host no longer has.
    - [Ping_every s]: the connection sends a Ping every [s] seconds (more than
      zero). When [s] seconds pass after a Ping with no frame of any kind from
      the peer, [read] raises [Failure]. A path that died is reported this
      way too: a failed write does not reach [read] on its own.
    - [Protocol_heartbeat]: the caller's protocol runs its own heartbeat and
      reconnects on a missing reply; the connection sends nothing of its own. *)
type liveness =
  | Ping_every of float
  | Protocol_heartbeat

val connect :
  liveness:liveness -> sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> url:string -> conn
(** [connect ~liveness ~sw ~env ~url] performs the full WSS handshake.

    [url] must be [wss://host[:port]/path[?query]]. Raises on
    DNS / TCP / TLS / HTTP / WS handshake failure with a [Failure] carrying a
    short diagnostic. *)

val read : conn -> inbound
(** Blocking read of the next inbound event. Raises [End_of_file] on EOF and
    [Failure] on a driver error or a [Ping_every] interval with no frame —
    matching the gateway reader's existing [Wss_closed] mapping (1006 / 1011). *)

val send_text : conn -> string -> unit
(** Send a Text frame. All these services speak JSON text. Returns once the
    frame is handed to the writer. *)

val close : conn -> unit
(** Tear down this connection: resolves the session switch's close signal,
    which cancels the driver fibers and closes the TLS flow and the underlying
    socket. Idempotent — subsequent calls are no-ops. After [close], [read]
    raises and [send_text] acts on a closed descriptor. *)

val spawn : conn -> (unit -> unit) -> unit
(** [spawn conn f] forks [f] on [conn]'s session switch, so [f] is cancelled
    when [close conn] tears the connection down. The gateway runs its reader
    loop through this so the reader's lifetime is the connection's: a
    per-connection close cancels the reader (its blocking [read] raises
    [Cancelled]) rather than leaking it on the gateway-wide switch. Call before [close]; forking onto an already-closed connection raises. *)

(** Pure bridge helpers, exposed for unit tests. *)
module For_testing : sig
  type nonrec inbound = inbound =
    | Message of string
    | Closed of
        { code : int
        ; reason : string
        }

  type event =
    | Ev_message of string
    | Ev_closed of
        { code : int
        ; reason : string
        }
    | Ev_eof
    | Ev_error of string
    | Ev_silent of { quiet_s : float }

  val read_event : event -> inbound
  (** Translate a bridge event to [inbound]; raises [End_of_file] on [Ev_eof]
      and [Failure] on [Ev_error] and [Ev_silent], exactly as [read] does. *)

  val message_to_event : Ws_direct_core.Connection.Message.t -> event option
  (** [Text] -> [Some (Ev_message payload)]; [Binary] -> [None] (Discord with
      compress=false never sends Binary on application frames). *)

  val close_to_event : code:int option -> reason:string -> event
  (** Map an endpoint Close (code optional per RFC 6455 §7.4) to [Ev_closed],
      defaulting a missing code to [close_code_no_status]. *)

  val close_code_no_status : int

  val client_tls_config : unit -> Tls.Config.client
  (** The process-wide cached TLS client configuration used by [connect].
      Read-only (no authenticator override; the "by design" note above
      stands). Exposed so the reconnect-path cache has a regression test:
      repeat calls must return the physically same config instead of
      reloading the system trust store per (re)connect. *)

  val make_test_conn : sw:Eio.Switch.t -> conn
  (** A connection with a real session switch + [spawn] / [close] but no socket
      (the wsd is a bare, never-driven endpoint; the event stream stays empty).
      For testing the reader-lifetime contract — that [spawn] forks on the
      session switch and [close] cancels it — without a live WS handshake. *)

  val watch_test_conn : clock:_ Eio.Time.clock -> liveness:liveness -> conn -> unit
  (** Start on [conn] what [connect] starts for [liveness]. *)

  val hear : conn -> unit
  (** Record a frame from the peer, as the endpoint does for every data,
      Ping and Pong frame. *)
end
