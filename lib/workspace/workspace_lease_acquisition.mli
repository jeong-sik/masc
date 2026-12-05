(** Acquiring a lease that can only be polled.

    A lease lives outside the process: nothing announces its release, so a
    caller attempts it, sleeps and attempts again. This module holds that
    retry schedule, and the way fibers of one process take their turns at a
    lease without giving the schedule up. It knows nothing of where the lease
    is kept; {!Workspace_utils_ops} gives it the workspace's lease as one
    function, an attempt: [true] means the lease is the caller's from now on.
    An attempt that is cancelled must not have taken the lease. *)

type outcome =
  | Acquired (** The lease is the caller's to release. *)
  | Contended (** The lease stayed held for as long as the caller retries. *)

val attempts : int
(** How many attempts one acquisition makes before it is [Contended]. *)

val poll : sleep:(float -> unit) -> (unit -> bool) -> outcome
(** Up to {!attempts} attempts with a sleep between two of them and none
    after the last. A sleep is drawn uniformly below a delay that starts at
    0.05 s and doubles up to 0.5 s ("full jitter"), so the sleeps of one
    acquisition add up to less than 23.25 s. *)

val in_turn
  :  sleep:(float -> unit)
  -> lease_ended:(unit -> unit)
  -> wait_for_mutex:
       (stop_waiting:(unit -> unit) -> (give_back:(unit -> unit) -> 'a) -> 'a option)
  -> (unit -> bool)
  -> (outcome -> 'a)
  -> 'a
(** [in_turn ~sleep ~lease_ended ~wait_for_mutex attempt run] is [run (poll
    ~sleep attempt)] for an Eio fiber, taking its turn among the fibers of
    this process that acquire the same lease.

    [wait_for_mutex] waits for the mutex those fibers share, as
    {!Cross_context_mutex.with_lock_until} does. The fiber that holds the
    mutex polls the lease and runs [run], which runs the caller's work under
    the lease and releases it. The release of the mutex wakes the fiber that
    has waited longest, at once: it does not find out at its next attempt.

    A waiting fiber makes no attempt. It sleeps the sleeps of {!poll} and is
    given [Contended] when they are spent, which is when a polling fiber
    gives up. Given the mutex before that, it polls with the attempts it has
    left. A fiber therefore never waits longer than {!poll} would and never
    makes more attempts, and only the holder of the mutex attempts the lease.

    [lease_ended] returns when the lifetime the lease was acquired with has
    passed. A fiber still inside [run] then gives the mutex back, so the next
    fiber polls and takes the lease over as any other caller may
    ({!while_lease_lasts}).

    [run] is called exactly once unless the caller is cancelled first. *)

val while_lease_lasts
  :  lease_ended:(unit -> unit)
  -> give_back:(unit -> unit)
  -> (unit -> 'a)
  -> 'a
(** [while_lease_lasts ~lease_ended ~give_back work] is [work ()] for an Eio
    fiber that holds the mutex of {!in_turn} and has just acquired the lease.
    [give_back] is called if [lease_ended] returns while [work] still runs. *)
