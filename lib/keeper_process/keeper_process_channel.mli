(** One connection between the server and a Keeper process.

    Each end first writes the digest of the messages its build speaks. The
    digest and its length are the one thing every build has in common. Frames
    follow only when the two are equal: a 32-bit big-endian length, then that
    many bytes of JSON. *)

type ('out, 'in_) t

type closed =
  | Peer_closed
  | Frame_refused of string
      (** The bytes were not a message of this wire. Where the next frame starts
          is not known, so nothing more is read as one. *)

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

val send : ('out, _) t -> 'out -> unit
(** Put the message behind those sent before it. Never suspends: {!run} writes
    it, and a message whose connection ends first is lost with it. *)

val run : (_, 'in_) t -> receive:('in_ -> unit) -> closed
(** Write what is sent and hand every message to [receive], one at a time, until
    the connection ends. The two go on beside each other, so an end that has
    much to say still listens. Cancelling it may leave half a frame written: the
    connection is then only good for closing. *)

val run_out : (_, _) t -> unit
(** After a refused frame: write what is sent and drop what comes, until the
    peer closes. *)
