(** Port knocking: [PortKnockTracker] of [detectors.py], and the parts of
    [PortKnockListener] in [bridge.py] that decide what a knock is and
    what signal a finished sequence makes. *)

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
  | Bad_window of float  (** Not a positive finite number of seconds. *)
  | Bad_max_peers of int  (** Not positive. *)

val default_window : float
(** 10 seconds. *)

val default_max_peers : int
(** 1024. *)

val create : ?window:float -> ?max_peers:int -> int list -> (t, error) result
(** A tracker for the ports in this order, checked in that order: the
    count, each port, the window, the peer limit. *)

val sequence : t -> int list

val record : t -> peer:string -> port:int -> now:float -> t * bool
(** A knock from [peer] on [port] at [now], seconds on a clock that does
    not go back. [true] when it completes the sequence: the peer's last
    knocks, none more than the window before [now], are the sequence's
    ports in order. The peer then starts again.

    - A one-port sequence completes on every knock on that port and keeps
      no state.
    - A peer the tracker does not hold is only taken on by a knock on the
      first port. When it already holds the peer limit, it first forgets
      every peer whose last knock is more than the window before [now],
      then, if still full, the peer whose last knock is oldest (on a tie,
      the one it took on first).
    - A held peer keeps the longest run of its latest knocks that starts
      the sequence, and is forgotten when none does. *)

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
