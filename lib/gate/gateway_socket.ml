(* See gateway_socket.mli for module rationale. *)

type 'conn transport =
  { connect : sw:Eio.Switch.t -> url:string -> 'conn
  ; read : 'conn -> Wss_connection.inbound
  ; send_text : 'conn -> string -> unit
  ; close : 'conn -> unit
  ; spawn : 'conn -> (unit -> unit) -> unit
  }

let wss ~env ~liveness =
  { connect = (fun ~sw ~url -> Wss_connection.connect ~liveness ~sw ~env ~url)
  ; read = Wss_connection.read
  ; send_text = Wss_connection.send_text
  ; close = Wss_connection.close
  ; spawn = Wss_connection.spawn
  }

type 'input reading =
  { message : string -> 'input
  ; closed : code:int -> reason:string -> 'input
  ; broken : exn -> 'input
  ; refused : exn -> 'input
  ; silent : 'input
  }

type 'conn attempt =
  { hello_heard : unit Eio.Promise.u
  ; mutable conn : 'conn option  (* [None] until the handshake is done. *)
  }

type ('conn, 'input) arrival =
  | Submitted of 'input
  | From of 'conn attempt * 'input

type ('conn, 'input) t =
  { sw : Eio.Switch.t
  ; env : Eio_unix.Stdenv.base
  ; hello_timeout_s : float
  ; transport : 'conn transport
  ; reading : 'input reading
  ; arrivals : ('conn, 'input) arrival Eio.Stream.t
  ; mutable attempt : 'conn attempt option
  }

(* A burst of frames waits in the socket and not in memory. *)
let mailbox_capacity = 64

let create ~sw ~env ~hello_timeout_s transport reading =
  { sw
  ; env
  ; hello_timeout_s
  ; transport
  ; reading
  ; arrivals = Eio.Stream.create mailbox_capacity
  ; attempt = None
  }

let sleep t seconds = Eio.Time.sleep (Eio.Stdenv.clock t.env) seconds

let now t =
  let now = Eio.Time.Mono.now (Eio.Stdenv.mono_clock t.env) in
  Int64.to_float (Mtime.to_uint64_ns now) /. 1e9

let is_current t attempt =
  match t.attempt with
  | Some current -> current == attempt
  | None -> false

(* {1 Input} *)

let submit t input = Eio.Stream.add t.arrivals (Submitted input)
let arrive t attempt input = Eio.Stream.add t.arrivals (From (attempt, input))

let rec next t =
  match Eio.Stream.take t.arrivals with
  | Submitted input -> input
  | From (attempt, input) -> if is_current t attempt then input else next t

let jittered seconds =
  let byte = Char.code (Crypto_rng.generate 1).[0] in
  seconds *. (0.75 +. (0.5 *. float_of_int byte /. 255.0))

let after_backoff t ~seconds input =
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    sleep t (jittered seconds);
    submit t (input ());
    `Stop_daemon)

(* {1 The connection} *)

let end_hello_wait attempt =
  ignore (Eio.Promise.try_resolve attempt.hello_heard () : bool)

let hello_heard t = Option.iter end_hello_wait t.attempt

(* Lets go first, so nothing that the closing sets off counts. *)
let close t =
  let attempt = t.attempt in
  t.attempt <- None;
  Option.iter
    (fun attempt ->
      end_hello_wait attempt;
      Option.iter t.transport.close attempt.conn)
    attempt

let rec read t attempt conn =
  match t.transport.read conn with
  (* Cancellation is how this reader is stopped, not a failure to report.
     [Wss_connection.close] cancels the switch that this fiber runs on, which is
     what makes the blocking [read] raise here. The only other way to it is the
     gateway's own switch going down. *)
  | exception Eio.Cancel.Cancelled _ -> ()
  | exception error -> if is_current t attempt then arrive t attempt (t.reading.broken error)
  | inbound when is_current t attempt ->
    (match inbound with
     | Wss_connection.Closed { code; reason } ->
       arrive t attempt (t.reading.closed ~code ~reason)
     | Wss_connection.Message text ->
       arrive t attempt (t.reading.message text);
       read t attempt conn)
  | Wss_connection.Closed _ | Wss_connection.Message _ -> ()

(* Off the drive loop, so a slow DNS or TLS handshake never stalls it, and
   reporting a failure cannot deadlock on a full mailbox. *)
let shake_hands t attempt ~url =
  match t.transport.connect ~sw:t.sw ~url with
  | conn when is_current t attempt ->
    attempt.conn <- Some conn;
    t.transport.spawn conn (fun () -> read t attempt conn)
  | conn -> t.transport.close conn
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> if is_current t attempt then arrive t attempt (t.reading.refused error)

let connect t ~url =
  close t;
  let heard, hello_heard = Eio.Promise.create () in
  let attempt = { hello_heard; conn = None } in
  t.attempt <- Some attempt;
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    Eio.Fiber.first
      (fun () -> Eio.Promise.await heard)
      (fun () ->
        sleep t t.hello_timeout_s;
        arrive t attempt t.reading.silent);
    `Stop_daemon);
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    shake_hands t attempt ~url;
    `Stop_daemon)

let connection t = Option.bind t.attempt (fun attempt -> attempt.conn)
let is_open t = Option.is_some (connection t)

let sender t =
  let bound = t.attempt in
  fun text ->
    match bound with
    | Some ({ conn = Some conn; _ } as attempt) when is_current t attempt ->
      t.transport.send_text conn text;
      true
    | Some _ | None -> false

let send t text = sender t text
