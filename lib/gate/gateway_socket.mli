(** The socket under a chat gateway: one connection attempt at a time, its
    reader, and the wait for the server's HELLO. {!Discord_gateway_client} and
    {!Slack_socket_client} drive their state machines over it.

    An attempt lasts from the handshake to the close. What comes from it counts
    only while it is the attempt in hand, so a late frame, a deadline or a failed
    handshake of an earlier one never reaches the state machine.

    Every function runs on the domain of the switch given to {!create}, except
    {!submit}. *)

(** What a connection can do. {!wss} in production, a fake in a test. *)
type 'conn transport =
  { connect : sw:Eio.Switch.t -> url:string -> 'conn
  ; read : 'conn -> Wss_connection.inbound
  ; send_text : 'conn -> string -> unit
  ; close : 'conn -> unit
  ; spawn : 'conn -> (unit -> unit) -> unit
  }

val wss :
  env:Eio_unix.Stdenv.base ->
  liveness:Wss_connection.liveness ->
  Wss_connection.conn transport

(** How a gateway puts what happens to an attempt into its own input. Each
    function runs only for the attempt in hand. *)
type 'input reading =
  { message : string -> 'input
  ; closed : code:int -> reason:string -> 'input  (** The server closed it. *)
  ; broken : exn -> 'input
      (** Reading raised. [End_of_file] when the stream ended without a Close. *)
  ; refused : exn -> 'input  (** The handshake failed. *)
  ; silent : 'input  (** No HELLO before the deadline. *)
  }

type ('conn, 'input) t

val create :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  hello_timeout_s:float ->
  'conn transport ->
  'input reading ->
  ('conn, 'input) t

(** {1 The connection} *)

val connect : (_, _) t -> url:string -> unit
(** Starts an attempt and lets go of the one before it. The handshake runs on a
    fiber of its own. The deadline for HELLO starts now: it covers a hung handshake
    and a socket that stays silent. *)

val hello_heard : (_, _) t -> unit
(** Ends the wait for HELLO. *)

val close : (_, _) t -> unit
(** Lets go of the attempt in hand and closes its connection. *)

val is_open : (_, _) t -> bool

val send : (_, _) t -> string -> bool
(** [false] when no connection is open. *)

val sender : (_, _) t -> string -> bool
(** [sender t] is bound to the connection that is open now. It answers [false] once
    that connection is gone, also when another one is open by then. *)

(** {1 Input of the state machine} *)

val next : (_, 'input) t -> 'input
(** The next input, from the attempt in hand or from {!submit}. *)

val submit : (_, 'input) t -> 'input -> unit
(** Adds an input that belongs to no attempt. Any domain may call it. *)

val after_backoff : (_, 'input) t -> seconds:float -> (unit -> 'input) -> unit
(** Submits an input after a wait between 75% and 125% of [seconds], so that
    servers which restart together do not reconnect together. *)

val now : (_, _) t -> float
(** Seconds on the monotonic clock. *)
