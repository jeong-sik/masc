(** Settles a wait whose receipt will not come. A run is closed only after its
    receipt was written, or when nobody was left to tell ({!Keeper_msg_async}).
    So this is a wait that was recorded while another turn read and acknowledged
    the receipt, one for a run of a Keeper that had this name before, or one for
    a run or a schedule wake that nothing records. A conversation that waits for
    one would wait forever. *)

val settle_lost : base_path:string -> keeper_name:string -> (unit, string) result
(** For every pending request of this Keeper whose run is closed and has no
    receipt in the outbox: has the Owner write the receipt of the recorded end
    again ({!Keeper_execute_background.retain_for_wait}) and resolve the wait
    with {!Keeper_semantic_execution.Source_lost}
    ({!Keeper_owner.settle_lost_receipt}). The Owner does both in one command
    and only while the wait is still pending, so a wait that arrived and was
    consumed since the sweep read it gets no second receipt, and two sweeps
    that overlap write one. An open run is left alone: its receipt is still to
    come. The state decides, never a time limit. Every request is tried even
    when one fails; the error lists the failures.

    A receipt echoes the request's arguments and origin only when the same
    Keeper UID still owns the run. An outstanding wait for a missing or
    unbound run gets an [unfinished] receipt with [Unknown] arguments and no
    route. A removed Keeper cannot receive even that receipt.

    A pending id the request store refuses as a request id is a schedule's
    receipt key ({!Keeper_receipt_wait_source}), which holds a character a
    request id cannot. A wake that holds the key, delivers a receipt and has not
    ended is left alone, like an open run. One that has ended without its
    receipt, and a key no row holds any more (the schedule was pruned, or an
    edit made it deliver to the queue), gets an [unfinished] receipt from
    {!Keeper_schedule_receipt.retain_unfinished}. *)

val after_wait : base_path:string -> keeper_name:string -> (unit, string) result
(** Run once a wait is recorded: the receipt, or the end of the run, may have
    come while the turn was ending, before the wait could see it. Resolves an
    arrived receipt ({!Keeper_receipt_wait_resolution.arrived}) and then
    {!settle_lost}. *)
