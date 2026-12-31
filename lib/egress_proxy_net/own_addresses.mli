type t =
  | V4 of Ipaddr.V4.t
  | V6 of { address : Ipaddr.V6.t; network : Ipaddr.V6.Prefix.t }
      (** [network] is the prefix the interface reaches without a router. *)

val read : unit -> (t list, string) result
(** The IPv4 and IPv6 addresses on this computer's network interfaces now. They
    change while the server runs (DHCP, a VPN), so nothing keeps the answer. One
    address that cannot be read makes the whole answer an error. *)

val of_octets :
  interface:string -> address:string -> netmask:string -> (t, string) result
(** One address from the octets the system gives. The netmask of an IPv4 address
    is not read. The error starts with the interface's name. *)
