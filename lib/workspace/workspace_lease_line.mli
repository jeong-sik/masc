(** The line of this process's fibers in front of a keyed workspace lease.

    A lease belongs to the workspace, and another process may have it. Among
    the fibers of one process the line decides whose turn at it comes next.
    The decision is {!Workspace_lease_line_laws}, proved in
    [proofs/lease_line]; this module keeps the state and wakes the fibers.

    A fiber waits for its turn as long as the turns before it last, and no
    fiber that comes later passes it. It is refused only when it has the lease
    already, or when the fiber in front is itself waiting, directly or through
    others, for a lease that the asking fiber has. Neither could go on then
    before one of the leases runs out. *)

type turn
(** One request for one lease. *)

val new_turn : unit -> turn
(** A turn that no other request of this process has. *)

val turn_number : turn -> int
(** Names the turn in the owner token of its lease. *)

val with_turn
  :  name:string
  -> holding:turn list
  -> turn
  -> (give_back:(unit -> unit) -> 'a)
  -> 'a option
(** [with_turn ~name ~holding turn work] waits for [turn] at the lease [name]
    and runs [work]. [holding] are the turns of the leases that the calling
    fiber already has. [None]: the wait would have closed a circle of fibers
    that wait for each other, and [work] did not run. It must be called from
    an Eio fiber.

    The turn is over when [work] ends or when [give_back ()] is called,
    whichever comes first, and the fiber that waited longest is woken then.
    [give_back] may be called more than once, and from any fiber. A fiber that
    is cancelled while it waits leaves the line. *)

val try_with_turn : name:string -> turn -> (give_back:(unit -> unit) -> 'a) -> 'a option
(** {!with_turn} for a fiber that does not wait. [None]: the lease is another
    turn's now, and the work did not run. *)

module For_testing : sig
  val standing : name:string -> int
  (** How many fibers wait for the lease [name] now. *)
end
