(** Where the bridge listens and what it connects to. *)

type t = { host : string; port : int }

val of_string : string -> (t, string) result
(** [HOST:PORT]. IPv6 is written in brackets. Without a host it is
    [127.0.0.1]. *)

val to_string : t -> string
val unbracketed : string -> string

(** Who can reach a listener. *)
type reach =
  | This_computer  (** Only loopback addresses are bound. *)
  | Any_address

type ip = Eio.Net.Ipaddr.v4v6

val stands_for : net:_ Eio.Net.t -> t -> (ip list, string) result
(** Every address of the host, IPv4 first. Never empty. *)

val to_bind : net:_ Eio.Net.t -> reach -> t -> (ip list, string) result
(** Those that a listener of this reach may bind. *)

val first : ip list -> (ip -> 'a) -> 'a
(** The first address with which the socket call does not fail. When none does,
    it fails as the last one did. *)

val is_this_computer : ip -> bool
(** A connection to it stays on this computer. *)

val ip_to_string : ip -> string

val peer : ip * int -> string
(** [127.0.0.1:9000] or [[::1]:9000]. *)
