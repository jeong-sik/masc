(** Acquiring a lease that can only be polled.

    A lease lives outside the process: nothing announces its release, so a
    caller attempts it, sleeps and attempts again. This module holds that
    retry schedule, and the way fibers of one process wait for a lease behind
    one another without giving the schedule up. It knows nothing of where the
    lease is kept; {!Workspace_utils_ops} gives it the workspace's lease. *)

type lease =
  { attempt : unit -> bool
    (** One attempt. [true] means the lease is the caller's from now on. An
        attempt that is cancelled must not have taken the lease. *)
  ; release : unit -> unit
    (** Gives back a lease [attempt] took. Must not raise and must not be
        cancellable. *)
  }

type outcome =
  | Acquired (** The lease is the caller's to release. *)
  | Contended (** Every attempt found the lease held. *)

val attempts : int
(** How many attempts one acquisition makes before it is [Contended]. *)

val poll : sleep:(float -> unit) -> lease -> outcome
(** Up to {!attempts} attempts with a sleep between two of them and none
    after the last. A sleep is drawn uniformly below a delay that starts at
    0.05 s and doubles up to 0.5 s ("full jitter"), so the sleeps of one
    acquisition add up to less than 23.25 s. *)

val behind_holder :
  sleep:(float -> unit)
  -> wait_for_mutex:(stop_waiting:(unit -> unit) -> (unit -> 'a) -> 'a option)
  -> lease
  -> (outcome -> 'a)
  -> 'a
(** [behind_holder ~sleep ~wait_for_mutex lease run] is [run (poll ~sleep
    lease)] for an Eio fiber, queued behind the fibers of this process that
    acquire the same lease.

    [wait_for_mutex] waits for the mutex those fibers share, as
    {!Cross_context_mutex.with_lock_until} does. The fiber that holds the
    mutex polls the lease and runs [run], which runs the caller's work under
    the lease and releases it. The others wait, and the holder's release
    wakes the next of them at once: it does not find out at its next attempt.

    A waiting fiber still makes the attempts of {!poll}, at the same pace.
    An attempt that succeeds takes the lease over there and then, and [run]
    is called without the mutex: the lease was free, or had run out under the
    mutex's holder. When the attempts are spent, [run] is given [Contended].
    Given the mutex, the fiber polls with the attempts it has left. A fiber
    therefore never waits longer than {!poll} would, and never makes more
    attempts.

    [run] is called exactly once unless the caller is cancelled first. A
    lease taken while waiting is released when the wait ends in an exception
    instead of in [run]. *)
