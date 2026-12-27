(** Hosts, addresses and origins: how a bind setting, the host of a URL and
    the loopback peer relate. Every function here answers from its
    arguments; no default or operator setting lives in this module. *)

(** {1 The loopback peer} *)

val loopback_peer : string
(** What a client on this machine dials to reach a listener on it:
    [127.0.0.1].

    A bind address is a different question. It may be a wildcard --
    {!is_unspecified_host} exists because 0.0.0.0 and :: mean "every
    interface" rather than a reachable peer -- so a client that reads a
    server's bind setting as its destination can end up dialing an address
    that is not one. *)

val loopback_origin : port:int -> string
(** [http://<loopback_peer>:<port>]: the origin a client on this machine
    dials to reach a listener on [port]. A request URL is this origin followed
    by a path. *)

(** {1 Loopback detection} *)

(** Treats ["localhost"] (case-insensitive, trimmed) and any IPv4/IPv6
    loopback literal as loopback. Unlike a prefix match, malformed
    addresses return [false] (so ["127.invalid"] is rejected). *)
val is_loopback_host : string -> bool

(** Convenience for [Uri.host]-style inputs. [None] → [false]. *)
val is_loopback_host_opt : string option -> bool

val is_loopback_origin : string -> bool
(** Whether text is an [http://] origin of a loopback host, with no userinfo,
    path, query or fragment. The local operator's key and session are read
    and sent for no other origin. *)

val is_unspecified_host : string -> bool
(** [true] for the wildcard bind addresses 0.0.0.0 and ::. A wildcard means
    "every interface", so it is not a peer any caller can reach back on. *)

type url_host =
  | Ip_address of Ipaddr.t
  | Host_name of string
(** The host of a URL: an IP address, or a name. *)

val url_host_of_string : string -> url_host
(** Read a host written without brackets, as a bind setting or [Uri.host]
    gives it. Text that {!Ipaddr.of_string} reads is an address; every other
    text is a name, kept as written. *)

val url_host_to_string : url_host -> string
(** The host as a URL spells it. An IPv6 address is put in square brackets
    (RFC 3986 section 3.2.2), so [::1] is ["[::1]"] and a port can follow it.
    An IPv4 address and a name are written as they are. *)

val url_host_is_loopback : url_host -> bool
(** {!is_loopback_host} of a host that is already read. *)

val dialed_host : url_host -> url_host
(** The host a client on this machine dials, given the one the server was told
    to listen on. A wildcard accepts at every address of its family and names
    none, so it is dialed at the loopback address of that family: 0.0.0.0 at
    127.0.0.1, and :: at ::1. Every other host is dialed as it is. *)

val http_origin : address:Ipaddr.t -> port:int -> string
(** ["http://<host>:<port>"] for a listener address, with the host spelled by
    {!url_host_to_string}: [http://127.0.0.1:8935], [http://[::1]:8935]. *)

val advertised_bind_address : Ipaddr.t -> Ipaddr.t
(** The address a client on this machine dials for a listener bound to the
    given address. The wildcards 0.0.0.0 and :: become 127.0.0.1; every other
    address is returned as it is, [::1] included. *)

val normalize_advertised_host : string -> string
(** Turn a host that may have been written as a bind setting into one a
    client can dial.

    | Input | Result |
    |---|---|
    | [0.0.0.0], [::] | {!loopback_peer} |
    | ["localhost"] (any case), [::1] | {!loopback_peer} |
    | [127.0.1.1] and the rest of 127.0.0.0/8 | unchanged |
    | anything else | unchanged, trimmed |

    The third row is the one to read twice: this is narrower than
    {!is_loopback_host}, which accepts the whole /8. An operator who writes
    127.0.1.1 named one interface and keeps it. A change that widens this
    has to edit the table above, which is the point of writing it down. *)

(** {1 URL text} *)

val trim_trailing_slashes : string -> string
(** Strip every trailing ['/'] from a URL-shaped value.  [""] and ["/"]
    both become [""].  Paths keep their root: use
    {!Env_config_core.strip_path_trailing_slashes} for those. *)

val normalize_loopback_base_url : string -> string
(** Strip trailing slashes from [base_url] and put its host through
    {!normalize_advertised_host}. Returns the input untouched when the host
    needs no rewrite, so a URL that is already dialable is not re-serialized.

    Note that {!Transport_read_model} has a function of the same name that
    always rebuilds through [Uri]. That one pairs the URL with a separate
    [host] field and the two have to agree (#29806); this one hands back a
    single URL and has no second value to keep in step. *)
