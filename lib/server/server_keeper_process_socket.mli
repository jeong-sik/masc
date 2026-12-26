(** A Unix socket at a path of any length.

    The kernel takes about a hundred bytes of path, which a workspace's
    directory can pass. A longer path is then named through a link in the
    system's temporary directory that is there for the one call; the socket
    itself is at its path. *)

val listen : path:string -> Unix.file_descr
(** A socket that listens at [path], in place of any that was there. Raises
    [Unix.Unix_error]. *)

val connect
  :  sw:Eio.Switch.t
  -> net:[> ([> `Generic ] as 'a) Eio.Net.ty ] Eio.Resource.t
  -> path:string
  -> 'a Eio.Net.stream_socket_ty Eio.Resource.t

val remove : path:string -> unit
