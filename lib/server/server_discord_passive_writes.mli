(** Passive chat rows the Discord gateway has taken and not yet written.

    Every Keeper shares the gateway's one event loop, and appending to a long
    transcript reads the whole file, so the gateway does not write on that loop.
    It adds the write here before it handles its next event. A job on the
    Keeper's ingress lane runs what is pending, and a triggered turn runs it
    before it reads the transcript. So a turn reads the rows of the passive
    messages the gateway handled before its trigger, however long the lane is
    held.

    The list is held in memory, as the lane's queue is: a process that stops
    loses what was pending. A trigger it had accepted can still run after the
    restart, and its turn then quotes without those rows with nothing saying
    so. *)

val add : base_path:string -> keeper_name:string -> (unit -> unit) -> unit
(** Puts a write at the end of the Keeper's list. It runs nothing and does not
    suspend. *)

val write_pending : base_path:string -> keeper_name:string -> unit
(** Runs, in the order they were added, the writes added before this call, and
    returns after all of them have finished, including one another fiber is
    running. A write added during the call is left for a later one. The caller
    can be cancelled while it waits for another fiber and between writes, never
    inside a write, and the writes it has not taken stay pending. A write that
    raises is dropped, the exception reaches the caller that ran it, and the
    ones behind it stay pending. A write must not call this function. *)
