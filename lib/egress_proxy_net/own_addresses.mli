val read : unit -> (Ipaddr.t list, string) result
(** The IPv4 and IPv6 addresses on this computer's network interfaces now. They
    change while the server runs (DHCP, a VPN), so nothing keeps the answer. *)
