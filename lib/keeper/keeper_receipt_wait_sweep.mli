(** Settles a wait whose run left neither a worker nor a receipt. The startup
    recovery writes an [unfinished] receipt for a run that never recorded its
    end, but it writes none when the active request list cannot be read, and a
    receipt write can fail. A conversation that waits for such a run would wait
    forever. *)

val settle_lost : base_path:string -> keeper_name:string -> (unit, string) result
(** For every pending request of this Keeper that has ended or been cut off
    and has no receipt in the outbox: has the Owner write one [unfinished]
    receipt and resolve the wait with {!Keeper_semantic_execution.Source_lost}
    ({!Keeper_owner.settle_lost_receipt}). The Owner does both in one command
    and only while the wait is still pending, so a wait that arrived and was
    consumed since the sweep read it gets no second receipt, and two sweeps
    that overlap write one. A request a worker may still own is left alone.
    The state decides, never a time limit. Every request is tried even when
    one fails; the error lists the failures.

    A receipt echoes the request's arguments and origin only when the same
    Keeper UID still owns the run. An outstanding wait for a missing or
    unbound run gets [Unknown] arguments and no route. A removed Keeper
    cannot receive even that receipt.

    A pending id the request store refuses as a request id is a schedule's
    receipt key ({!Keeper_receipt_wait_source}), which holds a character a
    request id cannot. A wake that holds the key, delivers a receipt and has not
    ended is left alone, like a run a worker may still own. One that has ended
    without its receipt, and a key no row holds any more (the schedule was
    pruned, or an edit made it deliver to the queue), gets an [unfinished]
    receipt from
    {!Keeper_schedule_receipt.retain_unfinished}. *)

val after_wait : base_path:string -> keeper_name:string -> (unit, string) result
(** Run once a wait is recorded: the receipt, or the end of the run, may have
    come while the turn was ending, before the wait could see it. Resolves an
    arrived receipt ({!Keeper_receipt_wait_resolution.arrived}) and then
    {!settle_lost}. *)
