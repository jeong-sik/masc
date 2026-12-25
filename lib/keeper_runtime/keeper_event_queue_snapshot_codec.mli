(** Snapshot encoding and decoding that cannot queue behind an owner-lock
    waiter.

    The shared executor runs recovery jobs that acquire Keeper owner locks.
    Readers and writers already holding those locks must not submit their
    codec work to it. This executor runs only the codec work below, and its
    workers never acquire an owner lock or submit to another pool. *)

val domain_count : int
(** Domains {!install} adds to the process: 1. *)

val install : sw:Eio.Switch.t -> _ Eio.Domain_manager.t -> unit
(** Install one independent encoding worker for the server switch lifetime.
    One worker is sufficient to break the shared-pool dependency; no Keeper
    admission or turn limit is imposed. Owner-switch cancellation interrupts
    submissions even when the writer masks its caller's cancellation. Switch
    release clears this installation without clearing a later installation.
    The worker collects on the minor heap the manager starts it with
    ({!Minor_heap.domain_mgr}). *)

val encode_state : Keeper_event_queue_state.t -> string
(** Construct and sanitize a snapshot once on the encoding worker. Return
    compact JSON when its writer accepts the values; otherwise use the JSON
    formatter, which also represents nonfinite scalars. Formatter failures
    and cancellation propagate without repeating construction or sanitization.
    Before installation, or from a non-Eio caller, encode in the caller's
    context. Neither path depends on the shared executor. *)

val decode : (string -> 'a) -> string -> 'a
(** [decode of_bytes bytes] is [of_bytes bytes], run on the encoding worker.
    [of_bytes] must be a pure parse: it takes no lock, performs no Eio
    operation and touches no state another domain can change, and it may run
    twice when the worker stops under it. Before installation, from a non-Eio
    caller, and once the owner switch is stopping, it runs in the caller's
    context, so a queue stays readable during shutdown. Its exceptions
    propagate. *)

val encode_row : (unit -> string) -> string
(** [encode_row to_line] is [to_line ()], run on the encoding worker. A
    transition log row holds the whole queue it was written against, so it
    costs what a snapshot does. [to_line] must be a pure encoding, under the
    conditions {!decode} sets for its parse, and it runs in the caller's
    context in the same cases: a transition is still written during
    shutdown. *)
