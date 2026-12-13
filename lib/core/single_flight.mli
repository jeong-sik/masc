(** Keyed two-stage single-flight coalescing before executor pool submission.

    Callers arriving while a flight for [key] is still [Queued] (not yet
    started reading on a worker) share that flight's result directly. Callers
    arriving after a worker has entered [Reading] do not receive a potentially
    stale pre-write snapshot; instead they share a single trailing flight that
    runs only after the current flight settles, waiting cooperatively as Eio
    fibers outside the worker pool so concurrent readers never occupy more than
    one pool worker per key.

    If a caller already running inside a pool worker
    ({!Executor_pool_ref.in_worker_context}) encounters an unclaimed [Queued]
    flight — either immediately or once an active [Reading] flight settles and
    promotes its trailing waiter to [Queued] — it steals and runs that flight
    inline so a worker never deadlocks waiting on a job queued behind itself.

    Outside Eio ({!Eio_guard.Non_eio}), callers run [compute] directly without
    creating or awaiting Eio promises. *)

type ('k, 'a) t

val create : ?initial_size:int -> unit -> ('k, 'a) t
(** Create a new single-flight coordinator. *)

val run
  :  ('k, 'a) t
  -> key:'k
  -> submit:((unit -> unit) -> unit)
  -> (unit -> 'a)
  -> 'a
(** [run t ~key ~submit compute] runs [compute] at most once per coalesced
    flight of [key].

    When the caller owns a new flight on a non-worker Eio fiber, [submit]
    schedules the flight's thunk onto the target pool (and may apply an outer
    cooperative gate before submitting). [submit] must be synchronous: it must
    not return before the scheduled thunk finishes or is cancelled, because
    [run] abandons an unclaimed flight as soon as [submit] returns.
    Cancellation of the owner releases an unclaimed flight so joined waiters
    retry instead of failing on another caller's cancellation. Exceptions
    raised by [compute] while not cancelled propagate with their original
    backtrace to the runner and joined waiters. *)
