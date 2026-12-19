(** A Slack message timestamp ([ts]): seconds on Slack's clock, a dot, and
    six digits of microseconds, such as [1700000000.000100]. Slack names a
    message in a channel by it, and a thread by its root message's [ts].
    The text is kept as Slack wrote it, to hand back to Slack. *)
type t

(** [Error] for anything else: a sign, a space, a leading zero in the
    seconds, another number of fraction digits, or seconds too large to
    count in microseconds. *)
val of_string : string -> (t, string) result

val to_string : t -> string

(** Microseconds since the epoch, on Slack's clock. *)
val microseconds : t -> int64

(** Earlier first, by {!microseconds}. *)
val compare : t -> t -> int

val equal : t -> t -> bool
