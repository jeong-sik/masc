(** Whether an operation's answer reached the one it was for.

    An adapter settles the handover; the operation waits for it before it is
    recorded as done. The Owner's stop cancels both. An answer the other side
    already holds must not be recorded as cut off by that stop. *)

type t

val create : unit -> t

(** The first result stands. *)
val settle : t -> (unit, string) result -> unit

(** [commit t write] runs [write] to its end even when the caller is cancelled,
    and settles with its result, or with [Error] when it raises. [write] must
    be short and local: the stop waits for it. *)
val commit : t -> (unit -> (unit, string) result) -> unit

(** Wait for the result. When the wait is cancelled, a [commit] that has begun
    is still waited for, and a handover that settled [Ok] is returned. In every
    other case the cancellation is raised. *)
val await : t -> (unit, string) result
