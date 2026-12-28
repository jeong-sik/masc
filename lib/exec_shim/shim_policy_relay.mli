(** Guest side of the Firecracker egress proxy. *)

val provisioned : path:string -> uid:int -> bool
(** True for a nonempty, private, owner-readable policy file on a read-only
    filesystem. Only absence yields false. Raises [Unix.Unix_error] on any
    other failure. Does not read the credential. *)

val listen_loopback : port:int -> backlog:int -> Unix.file_descr
(** Bind a nonblocking IPv4 listener restricted to the guest loopback.
    The caller owns the descriptor. *)

val relay : client:Unix.file_descr -> host:Unix.file_descr -> unit
(** Copy bytes between connected sockets, with one bounded buffer in each
    direction. Drain the reply after the client ends its request. Host EOF
    ends both directions. The caller owns and closes both descriptors.
    The caller must ignore SIGPIPE. Raises [Unix.Unix_error] on failure. *)

val forward : Unix.file_descr -> unit
(** In an unprivileged worker, open one host vsock connection to
    {!Exec_ssh_protocol.Relay.policy_port} for this client and relay its
    traffic. The caller owns the client socket. *)
