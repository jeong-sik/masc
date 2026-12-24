(** Acquiring a lease that can only be polled.

    A lease lives outside the process: nothing announces its release, so a
    caller attempts it, sleeps and attempts again. This module holds that
    retry schedule, and the way fibers of one process take their turns at a
    lease. It knows nothing of where the lease is kept;
    {!Workspace_utils_ops} gives it the workspace's lease as one function, an
    attempt: [true] means the lease is the caller's from now on. An attempt
    that is cancelled must not have taken the lease. *)

val poll
  :  sleep:(float -> unit)
  -> (unit -> bool)
  -> (unit, Masc_domain.System_error.lock_refusal) result
(** Up to 50 attempts with a sleep between two of them and none after the
    last; [Ok ()] when one of them took the lease. A sleep is drawn
    uniformly below a delay that starts at 0.05 s and doubles up to 0.5 s
    ("full jitter"), so the sleeps of one acquisition add up to less than
    23.25 s. *)

val in_turn
  :  sleep:(float -> unit)
  -> lease_ended:(unit -> unit)
  -> name:string
  -> holding:Workspace_lease_line.turn list
  -> Workspace_lease_line.turn
  -> (unit -> bool)
  -> (unit -> 'a)
  -> ('a, Masc_domain.System_error.lock_refusal) result
(** [in_turn ~sleep ~lease_ended ~name ~holding turn attempt work] acquires
    the lease for an Eio fiber that takes its turn among the fibers of this
    process ({!Workspace_lease_line.with_turn}), and runs [work] under it.
    [work] is what releases the lease.

    Only the fiber whose turn it is polls the lease. A waiting fiber makes no
    attempt, and waits however long the turns before it take: the end of a
    turn wakes the fiber that has waited longest, and a line that moves
    refuses nobody. An [Error] is one of two things: the lease answered none
    of the attempts of this fiber's own turn, or the wait would have closed a
    circle ({!Workspace_lease_line.with_turn}). [work] did not run then.

    [lease_ended] returns when the lifetime the lease was acquired with has
    passed, and must not raise. A fiber still inside [work] then ends its
    turn, so the next fiber polls and takes the lease over as any other caller
    may ({!while_lease_lasts}). A turn therefore ends within the time of one
    {!poll} and one lease lifetime. It lasts longer in two cases: the caller
    was already cancelled when it got the lease, or its work keeps the domain
    from running other fibers. *)

val while_lease_lasts
  :  lease_ended:(unit -> unit)
  -> give_back:(unit -> unit)
  -> (unit -> 'a)
  -> 'a
(** [while_lease_lasts ~lease_ended ~give_back work] runs [work] for an Eio
    fiber whose turn it is and which has just acquired the lease. [give_back]
    is called if [lease_ended] returns while [work] still runs.

    [work] is called exactly once, also when the caller is already
    cancelled: it is what releases the lease. In that one case nothing waits
    on [lease_ended], and the turn lasts until [work] ends. A value [work]
    returns is returned even if the caller was cancelled meanwhile; the
    cancellation is then the caller's to meet at its next cancellation point,
    as after a lock taken without a wait beside it. [lease_ended] must not
    raise. *)
