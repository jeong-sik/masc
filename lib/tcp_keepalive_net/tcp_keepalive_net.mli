(** A network whose TCP connections end when the other end can no longer be
    reached.

    A peer that is working on its answer sends nothing, and neither does one
    behind a path that is gone. A read cannot tell them apart; the kernel can.
    It sends an empty probe over a connection that has been quiet, and a
    reachable peer's kernel acknowledges it however long the answer takes.
    When no probe is acknowledged, the connection ends and its read fails with
    [ETIMEDOUT], or with the missing route or address that the kernel met on
    the way. *)

type net = [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t

val wrap : unreachable_within_s:(unit -> float) -> net -> net
(** [wrap ~unreachable_within_s net] is [net], except that a TCP connection it
    opens is probed once it has been quiet for a third of
    [unreachable_within_s ()], and ends after two thirds of it when nothing
    came back. The times are whole seconds, each at least one, so a value below
    nine ends a connection after six seconds. It is read once per connection.

    Data the kernel has sent and not seen acknowledged is not probed: the
    kernel sends it again and gives up on its own schedule. Unix sockets,
    accepted connections and datagrams are left as they are. A host that
    refuses the options leaves the connection open without them and the refusal
    is logged. *)
