(** Which server process holds a [Claimed] walk receipt.

    A process makes its incarnation, a random 128-bit value kept in memory
    only, the first time it asks for one, and keeps it until it exits. A
    [Claimed] receipt names the incarnation whose walk runs under it. One
    server process writes a workspace's walk receipts at a time, so a
    [Claimed] receipt of another incarnation was left by a process that
    stopped, and one of this incarnation belongs to a walk of this process. *)

type t = private string

(** This process's incarnation: the same value on every call. *)
val this_process : unit -> t

(** Refuses anything but 32 lowercase hex characters. *)
val of_string : string -> (t, string) result

val to_string : t -> string
val equal : t -> t -> bool
