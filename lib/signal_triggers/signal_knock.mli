(** Port knocking: what a knock is, and the signal that a finished sequence
    makes. [proofs/signal_knocks] decides when a sequence is finished. *)

type protocol = Tcp | Udp

val protocol_of_string : string -> protocol option
(** [tcp] or [udp] once whitespace is stripped ({!Signal_text.strip}) and
    ASCII letters are lowercased; [None] otherwise. *)

val protocol_to_string : protocol -> string

type t
(** Each peer's knocks toward the sequence. A value; {!record} gives the
    next one. *)

type error =
  | Sequence_length of int  (** Not 1 to 16 ports. *)
  | Port_out_of_range of int  (** Not 0 to 65535. *)
  | Bad_window of float  (** Not positive, or above 1e9 seconds. *)
  | Bad_max_peers of int  (** Not positive. *)

val default_window : float
(** 10 seconds. *)

val default_max_peers : int
(** 1024. *)

val create : ?window:float -> ?max_peers:int -> int list -> (t, error) result
(** A tracker for the ports in this order, checked in that order: the
    count, each port, the window, the peer limit. *)

val sequence : t -> int list

val record : t -> peer:string -> port:int -> now:int -> t * bool
(** A knock from [peer] on [port] at [now], nanoseconds on a clock that does
    not go back. [true] when it finishes the sequence
    ([Signal_knock_laws.knocked]). When more peers knock than the limit, the
    one that was quiet longest is forgotten. A peer that began the sequence
    counts until then, also after a knock on a wrong port. *)

val looks_like_browser_probe : string -> bool
(** [_looks_like_browser_probe]: the first bytes of a TCP connection open
    a TLS handshake ([0x16 0x03]), the HTTP/2 preface, or a line that
    starts with an HTTP method and a space ([GET], [POST], [PUT],
    [DELETE], [HEAD], [OPTIONS], [PATCH], [CONNECT], [TRACE]) or with
    [host:] in any case, after any leading [\r] and [\n]. Such a
    connection is not a knock. Python looked at the first 64 bytes of the
    connection only; the caller passes at most those. *)

val signal : protocol -> peer:string -> t -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [port_knock] signal for a finished sequence, without
    [trigger_kind] and [observed_at]: [protocol], [peer], and [sequence],
    the tracker's ports. *)
