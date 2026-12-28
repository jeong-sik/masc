(* A Firecracker guest has no NIC in policy mode. The host proxy owns
   authentication and destination checks. No HTTP bytes are parsed here. *)
module Relay = Exec_ssh_protocol.Relay

external provisioned : path:string -> uid:int -> bool = "ocaml_shim_agent_policy_provisioned"
external connect_host : int -> Unix.file_descr = "ocaml_shim_agent_connect_vsock_host"

let close fd = try Unix.close fd with Unix.Unix_error _ -> ()

let listen_loopback ~port ~backlog =
  let fd = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
  match
    Unix.set_nonblock fd;
    Unix.bind fd (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
    Unix.listen fd backlog
  with
  | () -> fd
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    close fd;
    Printexc.raise_with_backtrace exn bt
;;

(* Only a connect, a stalled write or a half-closed tunnel needs a
   deadline. An established idle tunnel can remain open. *)
let connect_timeout_sec = 15.
let drain_timeout_sec = 30.

let rec wait ~deadline (reads, writes) =
  let timeout =
    match deadline with
    | None -> -1.
    | Some stop -> max 0. (stop -. Shim_clock.elapsed_seconds ())
  in
  match Unix.select reads writes [] timeout with
  | [], [], _ -> raise (Unix.Unix_error (Unix.ETIMEDOUT, "policy relay", ""))
  | readable, writable, _ -> readable, writable
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ~deadline (reads, writes)
;;

(* One fixed buffer per direction. While bytes await a partial write, only
   the opposite direction can read more. *)
type direction =
  { source : Unix.file_descr
  ; sink : Unix.file_descr
  ; bytes : bytes
  ; mutable offset : int
  ; mutable pending : int
  }

let direction source sink =
  { source; sink; bytes = Bytes.create Relay.max_payload_bytes; offset = 0; pending = 0 }
;;

let watch d (reads, writes) =
  if d.pending = 0 then (d.source :: reads, writes) else (reads, d.sink :: writes)
;;

type step = Wait | Moved | Eof

let transfer d (reads, writes) =
  try
    if d.pending = 0 && List.memq d.source reads then (
      d.pending <- Unix.read d.source d.bytes 0 (Bytes.length d.bytes);
      d.offset <- 0;
      if d.pending = 0 then Eof else Moved)
    else if d.pending > 0 && List.memq d.sink writes then (
      let count = Unix.single_write d.sink d.bytes d.offset d.pending in
      if count = 0 then raise (Unix.Unix_error (Unix.EPIPE, "policy write", ""));
      d.offset <- d.offset + count;
      d.pending <- d.pending - count;
      Moved)
    else Wait
  with Unix.Unix_error ((Unix.EINTR | Unix.EWOULDBLOCK | Unix.EAGAIN), _, _) -> Wait
;;

let relay ~client ~host =
  Unix.set_nonblock client;
  Unix.set_nonblock host;
  let request = direction client host and response = direction host client in
  let rec loop ~sending ~progress_at =
    let watching = watch response ([], []) in
    let watching = if sending then watch request watching else watching in
    let deadline =
      if sending && request.pending = 0 && response.pending = 0 then None
      else Some (progress_at +. drain_timeout_sec)
    in
    let ready = wait ~deadline watching in
    (* Firecracker turns a host Unix socket EOF into a shutdown of both
       vsock directions. We read EOF only after forwarding all response
       bytes. A refusal may also close the host while we are writing. *)
    match transfer response ready with
    | Eof -> ()
    | (Wait | Moved) as received ->
      let sent =
        if not sending then Wait
        else
          try
            match transfer request ready with
            | Eof ->
              (* A TCP client can finish its request and still expect a
                 response. Never close the guest's receive side here. *)
              Unix.shutdown host Unix.SHUTDOWN_SEND;
              Eof
            | (Wait | Moved) as step -> step
          with Unix.Unix_error ((Unix.EPIPE | Unix.ENOTCONN | Unix.ESHUTDOWN), _, _) -> Eof
      in
      let progress_at =
        if sent = Wait && received = Wait then progress_at else Shim_clock.elapsed_seconds ()
      in
      loop ~sending:(sending && sent <> Eof) ~progress_at
  in
  loop ~sending:true ~progress_at:(Shim_clock.elapsed_seconds ())
;;

let forward client =
  let host = connect_host Relay.policy_port in
  Fun.protect ~finally:(fun () -> close host) (fun () ->
    let deadline = Some (Shim_clock.elapsed_seconds () +. connect_timeout_sec) in
    ignore (wait ~deadline ([], [ host ]));
    match Unix.getsockopt_error host with
    | Some error -> raise (Unix.Unix_error (error, "connect(AF_VSOCK)", ""))
    | None -> relay ~client ~host)
;;
