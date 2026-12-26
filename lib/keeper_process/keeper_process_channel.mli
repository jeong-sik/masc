(** One connection between the server and a Keeper process.

    Each end first writes the digest of the messages its build speaks. Frames
    follow only when the two are equal: a 32-bit big-endian length, then that
    many bytes of JSON. *)

type ('out, 'in_) t

type closed =
  | Peer_closed
  | Frame_refused of string
      (** The bytes were not a message of this wire. The connection is of no
          further use: where the next frame starts is not known. *)

val closed_to_string : closed -> string

type greeting =
  | Same_wire
  | Other_wire of string  (** The peer's digest. *)
  | No_greeting of closed

val greet : [> [> `Generic ] Eio.Net.stream_socket_ty ] Eio.Resource.t -> greeting
(** Write this build's digest and read the peer's. *)

val keeper_end
  :  [> [> `Generic ] Eio.Net.stream_socket_ty ] Eio.Resource.t
  -> (Keeper_process_wire.to_server, Keeper_process_wire.to_keeper) t

val server_end
  :  [> [> `Generic ] Eio.Net.stream_socket_ty ] Eio.Resource.t
  -> (Keeper_process_wire.to_keeper, Keeper_process_wire.to_server) t

val send : ('out, _) t -> 'out -> (unit, closed) result
(** Whole frames, one at a time, whichever fibers call it. A frame that was
    started is finished before a cancelled caller goes on. *)

val receive : (_, 'in_) t -> ('in_, closed) result
(** For one fiber. *)
