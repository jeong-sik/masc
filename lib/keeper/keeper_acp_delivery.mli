(** One line of notices that several fibers fill and one empties.

    The frames of an ACP host and the MCP calls of its model arrive on fibers of
    their own, and telling the Keeper about one can wait. Whoever is telling
    goes on until the line is empty, so the notices are told one at a time, in
    the order {!step} queued them. *)

type 'notice t

val create : tell:('notice -> unit) -> 'notice t

val step : 'notice t -> (unit -> 'notice list * 'a) -> 'a
(** Runs the function while no other step runs, and queues what it returns.
    State that only steps touch therefore changes in the order of the line. The
    function must not wait. Nothing is told before {!deliver}. *)

val deliver : 'notice t -> unit
(** Tells what is queued, or leaves it to the fiber that is already telling.
    When [tell] raises, the exception passes and the rest stays queued for the
    next call. [tell] runs outside every step. *)

val settle : 'notice t -> unit
(** {!deliver}, and in a fiber it also waits until nobody is telling. *)
