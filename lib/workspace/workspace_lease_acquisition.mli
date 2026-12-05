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
  | Contended (** The caller's retries were spent without the lease. *)

val attempts : int
(** How many attempts the retry schedule has. An acquisition that waited its
    turn out is [Contended] after the sleeps of that many attempts, though it
    made fewer of them, or none. *)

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
(** [in_turn ~sleep ~lease_ended ~wait_for_mutex attempt run] acquires the
    lease for an Eio fiber that takes its turn among the fibers of this
    process acquiring the same lease, and calls [run] with the outcome.

    [wait_for_mutex] waits for the mutex those fibers share, as
    {!Cross_context_mutex.with_lock_until} does. The fiber that holds the
    mutex polls the lease and runs [run], which runs the caller's work under
    the lease and releases it. The release of the mutex wakes the waiting
    fibers at once, in the order they waited: none finds out at its next
    attempt. A fiber that arrives in the scheduler turn of a release can
    still be ahead of the fiber it woke.

    A waiting fiber makes no attempt. It sleeps the sleeps of {!poll} and is
    given [Contended] when they are spent, which is when a polling fiber
    gives up. Given the mutex before that, it polls with the attempts it has
    left. A fiber therefore never waits longer than {!poll} would and never
    makes more attempts, and only the holder of the mutex attempts the lease.

    [lease_ended] returns when the lifetime the lease was acquired with has
    passed, and must not raise. A fiber still inside [run] then gives the
    mutex back, so the next fiber polls and takes the lease over as any other
    caller may ({!while_lease_lasts}). Until then a fiber behind the holder
    makes no attempt, also when the lease's store has stopped counting the
    lease sooner than [lease_ended] says.

    [run] is called exactly once, unless the acquisition ends before the
    lease has answered: in a cancelled wait, or in an exception of [sleep]
    or [attempt]. *)

val while_lease_lasts
  :  lease_ended:(unit -> unit)
  -> give_back:(unit -> unit)
  -> (unit -> 'a)
  -> 'a
(** [while_lease_lasts ~lease_ended ~give_back work] runs [work] for an Eio
    fiber that holds the mutex of {!in_turn} and has just acquired the lease.
    [give_back] is called if [lease_ended] returns while [work] still runs.

    [work] is called exactly once, also when the caller is already
    cancelled: it is what releases the lease. In that one case nothing waits
    on [lease_ended], and the mutex is held until [work] ends. A value [work]
    returns is returned even if the caller was cancelled meanwhile; the
    cancellation is then the caller's to meet at its next cancellation point,
    as after a lock taken without a wait beside it. An exception of
    [lease_ended] cancels [work] and is raised. *)
