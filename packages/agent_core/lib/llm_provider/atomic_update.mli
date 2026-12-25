(** Lock-free change of a value several fibers or domains write. *)

val apply : 'a Atomic.t -> ('a -> 'a) -> unit
(** Replaces what the cell holds with the function's result. When another
    writer changed the cell in between, the function runs again on the new
    value, so it must have no effect of its own. *)
