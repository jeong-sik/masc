(** Where a caller's domain sends work that would hold its other fibers.

    The host that owns the domains passes the runner. The work performs no Eio
    operation, and an exception it raises reaches the caller. The runner
    outlives every fiber that uses it: one that has stopped raises in the
    caller instead of doing the work. *)

type t = { offload : 'a. (unit -> 'a) -> 'a }

val in_place : t
(** The calling fiber does the work. *)
