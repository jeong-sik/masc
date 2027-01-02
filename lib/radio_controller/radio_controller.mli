(** A short-lived stdio connection to an independently supervised station.
    The station alone owns playout and its state directory. *)

val run :
  Eio_unix.Stdenv.base ->
  socket_path:string -> greeting:string -> timeout:float -> retry:float ->
  (unit, string) result
(** Connect to the private Unix socket at [socket_path] and require an
    exact echo of [greeting], including its terminating newline. [timeout]
    is the total number of seconds for discovery, connection and greeting.
    On a missing socket or refused connection, wait [retry] seconds
    before trying again, within that same deadline.

    After authentication, relay bytes in both directions. EOF on stdin
    ends only the request stream. Drain replies until the station closes
    its side. A failure ends this session without replaying any bytes.
    Cancellation propagates. The caller retains both standard streams. *)
