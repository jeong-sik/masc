(** Whether an address is a public global unicast destination, by the IANA
    IPv4 and IPv6 special-purpose address registries (RFC 6890), beyond this
    computer and its IPv6 networks. The egress proxy and [Outbound_address] both refuse every other
    address. *)

type refusal =
  | Loopback
  | Unspecified
  | Private_network
      (** RFC 1918 IPv4, IPv6 unique local [fc00::/7], and the deprecated
          IPv6 site-local [fec0::/10]. *)
  | Shared_address_space  (** [100.64.0.0/10], RFC 6598 carrier-grade NAT. *)
  | Link_local  (** [169.254.0.0/16] and [fe80::/10]. *)
  | Multicast
  | Reserved
      (** Documentation, benchmarking, IETF protocol assignment, discard-only
          and the reserved [240.0.0.0/4] block, broadcast included. For IPv6,
          every address outside global unicast [2000::/3], and inside it
          [2001::/23], [2001:db8::/32], 6to4 [2002::/16] and [3fff::/20]. *)
  | This_computer  (** On one of this computer's network interfaces. *)
  | Attached_network
      (** In the IPv6 prefix of one of this computer's network interfaces. *)
  | Own_addresses_unread
      (** The system did not say which addresses this computer has.
          {!own_addresses} writes why to the log. No detail is given here,
          because a refusal is shown to whoever asked for the address. *)

val refusal_to_string : refusal -> string
(** A phrase for a reply a model or an operator reads, such as
    ["loopback address"]. *)

val ip_refusal : Ipaddr.t -> refusal option
(** [None] admits the address. An IPv4-mapped IPv6 address
    ([::ffff:a.b.c.d]) and a well-known-prefix NAT64 address
    ([64:ff9b::a.b.c.d], RFC 6052) are judged as the IPv4 address they
    carry. Reads this computer's addresses each time. *)

val refusal_given :
  own:(unit -> (Own_addresses.t list, unit) result) -> Ipaddr.t -> refusal option
(** {!ip_refusal} with the reading of this computer's addresses given. It is
    read only for an address that no special-purpose range refuses. *)

val own_addresses : unit -> (Own_addresses.t list, unit) result
(** This computer's addresses, as {!ip_refusal} reads them. The log says why they
    could not be read once, and again when the cause changes. *)

val is_own : Own_addresses.t list -> Ipaddr.t -> bool
(** Whether the address leads to one of these, in a private range too. It is
    judged by the IPv4 address it carries, as in {!ip_refusal}. *)

val of_eio : Eio.Net.Ipaddr.v4v6 -> Ipaddr.t
