(** Guest side of the egress proxy. *)

type route =
  | Host_vsock  (** a Firecracker guest's vsock to the host *)
  | Mounted_socket of string  (** the host socket mounted in an Apple guest *)

(** How the host learns that the client has finished its request. *)
type request_framing =
  | Raw  (** the bytes as they are, then a send-half-close *)
  | Blocks
      (** {!Exec_ssh_protocol.Relay.input_block_header_bytes} blocks and a
          zero-length one. container 1.6.1 loses the reply when a mounted
          socket is half-closed while 100 KB is still under way. *)

val mounted_socket : string -> route option
(** The route through the socket at this path. [None] when nothing is there.
    Raises [Unix.Unix_error] when something other than a socket is. *)

val provisioned : path:string -> uid:int -> bool
(** True for a nonempty, private, owner-readable policy file on a read-only
    filesystem. Only absence yields false. Raises [Unix.Unix_error] on any
    other failure. Does not read the credential. *)

val listen_loopback : port:int -> backlog:int -> Unix.file_descr
(** Bind a nonblocking IPv4 listener restricted to the guest loopback.
    The caller owns the descriptor. *)

val relay : request_framing -> client:Unix.file_descr -> host:Unix.file_descr -> unit
(** Copy bytes between connected sockets, with one bounded buffer in each
    direction. Drain the reply after the client ends its request. Host EOF
    ends both directions. The caller owns and closes both descriptors.
    The caller must ignore SIGPIPE. Raises [Unix.Unix_error] on failure. *)

val forward : route -> Unix.file_descr -> unit
(** In an unprivileged worker, open one host connection for this client and
    relay its traffic. The vsock port is
    {!Exec_ssh_protocol.Relay.policy_port}. The caller owns the client
    socket. *)
