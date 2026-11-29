(** Unix-domain socket binding for the gRPC workspace service.

    Separate-process workers (browser/DOS addon lanes) connect to the
    workspace over [<base-path>/.masc/grpc.sock] instead of the loopback
    TCP port. The socket file is owner-only (0600); the parent directory
    is created 0700 when missing (an existing directory keeps its own
    permissions). A stale file from a dead server is removed after the
    kernel refuses the bind, never before — a live listener keeps its
    path.

    Client-side dialing is not served yet: grpc-direct 0.2.6's
    [Client.connect] is TCP-only ([Eio.Net.getaddrinfo_stream]), so
    [MASC_GRPC_UDS] stays disabled until an h2-over-uds client exists.
    Until then this module is the server half (bind + lifecycle) with a
    dedicated test. *)

val path : base_path:string -> string
(** [<base-path>/.masc/grpc.sock]. *)

val bind :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  path:string ->
  [ `Generic | `Unix ] Eio.Net.listening_socket_ty Eio.Resource.t
(** Ensure the socket's parent directory (creating it 0700 when missing —
    an existing directory keeps its own permissions), bind the unix-domain
    listener, and set the socket file to 0600. When the kernel refuses the
    bind with EADDRINUSE, a file proven stale (dead socket or non-socket)
    is removed and the bind retried once; a live listener is never
    unlinked. (Eio removes the socket file when the switch closes.) *)

val serve :
  ?authorize_request:
    (H2.Request.t ->
    (Server_grpc_listener.rpc_auth_identity, string) result) ->
  env:Eio_unix.Stdenv.base ->
  base_path:string ->
  Grpc_eio.Server.t ->
  (unit, Server_grpc_listener.failure) result
(** Bind the unix-domain socket and serve the same request handler as the
    loopback TCP listener. Blocks until cancelled; removes the socket file
    on exit. The caller forks it into the listener fiber. *)
