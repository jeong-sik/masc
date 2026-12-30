(* A guest has no NIC in policy mode. The host proxy owns authentication and
   destination checks. No HTTP bytes are parsed here. *)
module Relay = Exec_ssh_protocol.Relay

type route =
  | Host_vsock
  | Mounted_socket of string

type request_framing =
  | Raw
  | Blocks

external provisioned : path:string -> uid:int -> bool = "ocaml_shim_agent_policy_provisioned"
external connect_host : int -> Unix.file_descr = "ocaml_shim_agent_connect_vsock_host"

let close fd = try Unix.close fd with Unix.Unix_error _ -> ()

let mounted_socket path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_SOCK; _ } -> Some (Mounted_socket path)
  | { Unix.st_kind = Unix.(S_REG | S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO); _ } ->
    raise (Unix.Unix_error (Unix.ENOTSOCK, "lstat", path))
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
;;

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
   the opposite direction can read more. The first [header] bytes hold the
   length of the block that follows them. *)
type direction =
  { source : Unix.file_descr
  ; sink : Unix.file_descr
  ; header : int
  ; bytes : bytes
  ; mutable offset : int
  ; mutable pending : int
  }

let direction framing source sink =
  let header, payload =
    match framing with
    | Raw -> 0, Relay.max_payload_bytes
    | Blocks -> Relay.input_block_header_bytes, Relay.input_block_max_bytes
  in
  { source; sink; header; bytes = Bytes.create (header + payload); offset = 0; pending = 0 }
;;

let queue d length =
  if d.header > 0 then Bytes.set_uint16_be d.bytes 0 length;
  d.offset <- 0;
  d.pending <- d.header + length
;;

let watch d (reads, writes) =
  if d.pending = 0 then (d.source :: reads, writes) else (reads, d.sink :: writes)
;;

type step = Wait | Moved | Eof

let transfer d (reads, writes) =
  try
    if d.pending = 0 && List.memq d.source reads then (
      match Unix.read d.source d.bytes d.header (Bytes.length d.bytes - d.header) with
      | 0 -> Eof
      | length -> queue d length; Moved)
    else if d.pending > 0 && List.memq d.sink writes then (
      let count = Unix.single_write d.sink d.bytes d.offset d.pending in
      if count = 0 then raise (Unix.Unix_error (Unix.EPIPE, "policy write", ""));
      d.offset <- d.offset + count;
      d.pending <- d.pending - count;
      Moved)
    else Wait
  with Unix.Unix_error ((Unix.EINTR | Unix.EWOULDBLOCK | Unix.EAGAIN), _, _) -> Wait
;;

type sending =
  | Open
  | Ending (* the zero-length block is still being written *)
  | Ended

let relay framing ~client ~host =
  Unix.set_nonblock client;
  Unix.set_nonblock host;
  let request = direction framing client host and response = direction Raw host client in
  (* A TCP client can finish its request and still expect a response. Never
     close the guest's receive side here. *)
  let end_request () =
    match framing with
    | Raw -> Unix.shutdown host Unix.SHUTDOWN_SEND; Ended
    | Blocks -> queue request 0; Ending
  in
  let send sending ready =
    match sending with
    | Ended -> Ended, Wait
    | Open | Ending ->
      (try
         match transfer request ready with
         | Wait -> sending, Wait
         | Eof -> end_request (), Moved
         | Moved ->
           (if sending = Ending && request.pending = 0 then Ended else sending), Moved
       with Unix.Unix_error ((Unix.EPIPE | Unix.ENOTCONN | Unix.ESHUTDOWN), _, _) ->
         Ended, Moved)
  in
  let rec loop ~sending ~progress_at =
    let watching = watch response ([], []) in
    let watching =
      match sending with
      | Open | Ending -> watch request watching
      | Ended -> watching
    in
    let deadline =
      if sending = Open && request.pending = 0 && response.pending = 0 then None
      else Some (progress_at +. drain_timeout_sec)
    in
    let ready = wait ~deadline watching in
    (* Firecracker turns a host Unix socket EOF into a shutdown of both
       vsock directions. We read EOF only after forwarding all response
       bytes. A refusal may also close the host while we are writing. *)
    match transfer response ready with
    | Eof -> ()
    | (Wait | Moved) as received ->
      let sending, sent = send sending ready in
      let progress_at =
        if sent = Wait && received = Wait then progress_at else Shim_clock.elapsed_seconds ()
      in
      loop ~sending ~progress_at
  in
  loop ~sending:Open ~progress_at:(Shim_clock.elapsed_seconds ())
;;

let forward route client =
  match route with
  | Host_vsock ->
    let host = connect_host Relay.policy_port in
    Fun.protect ~finally:(fun () -> close host) (fun () ->
      let deadline = Some (Shim_clock.elapsed_seconds () +. connect_timeout_sec) in
      ignore (wait ~deadline ([], [ host ]));
      match Unix.getsockopt_error host with
      | Some error -> raise (Unix.Unix_error (error, "connect(AF_VSOCK)", ""))
      | None -> relay Raw ~client ~host)
  | Mounted_socket path ->
    let host = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    Fun.protect ~finally:(fun () -> close host) (fun () ->
      (* On Linux the send timeout also bounds a connect that waits for room
         in the listener's queue (unix(7)). *)
      Unix.setsockopt_float host Unix.SO_SNDTIMEO connect_timeout_sec;
      Unix.connect host (Unix.ADDR_UNIX path);
      relay Blocks ~client ~host)
;;
