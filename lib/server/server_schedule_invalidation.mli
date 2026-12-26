val start : sw:Eio.Switch.t -> mono_clock:_ Eio.Time.Mono.t -> unit
(** Install the schedule store's change observer and the worker that
    announces for it. On the writer the observer only enqueues the workspace;
    the worker publishes coalesced invalidations to SSE observers. *)

val announce : base_path:string -> unit
(** The schedule runner recorded a tick that changed the holds on the list:
    publish the invalidation now. A failed publication is counted on
    [SseBroadcastFailures] and logged. *)
