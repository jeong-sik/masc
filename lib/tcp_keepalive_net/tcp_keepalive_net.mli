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
    opens is probed whenever it has been quiet for a ninth of
    [unreachable_within_s ()], and ends after eight of them when nothing came
    back. An outage of up to six does not end it. The time is read once per
    connection, and its ninth is cut to whole seconds, at least one: 90 probes
    every 10 seconds and ends at 80, 60 every 6 and ends at 48, and anything
    below 18 every second and ends at 8.

    Data that the kernel has sent and not seen acknowledged is sent again on
    the kernel's own schedule. Linux sends no probe meanwhile, and gives up
    after about 15 minutes unless the host says otherwise. Unix sockets,
    accepted connections and datagrams are left as they are. A host that
    refuses the options leaves the connection open without them and the refusal
    is logged. *)
