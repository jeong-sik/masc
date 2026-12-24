(** The routes that listen on a port or a socket without asking who calls.
    Each runs until it fails. *)

module Address = Signal_bridge_address
module Delivery = Signal_bridge_delivery

val datagrams :
  Delivery.t -> Address.reach -> Address.t -> longest:int ->
  (peer:string -> string -> Delivery.signal option) -> unit
(** The signal that each datagram makes, if any. No more than [longest] bytes
    of one are read. *)

val tcp : Delivery.t -> Address.reach -> Address.t -> unit
(** A signal for each line that a client sends: at most 64, until it is silent
    for two seconds or a minute is over. A browser and a line past 65,536 bytes end the
    connection. *)

val unix_socket : Delivery.t -> string -> unit
(** The same on a socket that only this user can open. A socket that a killed
    bridge left there is replaced; anything else in its place is not. *)

val knocks : Delivery.t -> Address.reach -> host:string -> Signal_triggers.Knock.t -> unit
(** A connection is a knock unless a browser makes it. *)

type room
(** For the clients of a route, on all its ports together. *)

val room : int -> room

val clients :
  Delivery.t -> sw:Eio.Switch.t -> room ->
  [ `Generic | `Unix ] Eio.Net.listening_socket_ty Eio.Resource.t ->
  ([ `Generic | `Unix ] Eio.Net.stream_socket_ty Eio.Resource.t -> Eio.Net.Sockaddr.stream -> unit) -> 'a
(** Hands over each client. One that comes while the room is full is turned
    away. *)

val listen :
  Delivery.t -> sw:Eio.Switch.t -> Address.reach -> Address.t ->
  [ `Generic | `Unix ] Eio.Net.listening_socket_ty Eio.Resource.t

val peer : Eio.Net.Sockaddr.stream -> string
