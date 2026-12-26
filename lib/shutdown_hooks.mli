(** Shutdown_hooks — centralised graceful shutdown sequencer.

    Wired into the SIGINT / SIGTERM signal handlers in
    [bin/main_eio] and [bin/main_stdio_eio]; stops Keeper owners
    first, then drains SSE sessions and
    clears session-identity state. Each step is timed via
    [Unix.gettimeofday] and logged through [Log.Server.info] so
    operators can attribute slow shutdowns to a specific stage.

    Internal state (the [keeper_shutdown_ref] WORM
    [Atomic.t (unit -> unit) option]) is hidden — callers consume
    only the registration entry point and the runner.

    @since 0.5.0 *)

val register_keeper_shutdown : (unit -> unit) -> unit
(** Stash the Keeper-owner shutdown function for
    {!run_all} to invoke first during shutdown. The slot is a single-writer
    [Atomic.t]; calling [register_keeper_shutdown] more than
    once silently overwrites the previous value (last-writer
    wins), matching the existing single-bootstrap pattern. *)

val register_sse_cleanup : (unit -> int * int) -> unit
(** Register a cleanup callback for SSE clients. Returns (closed_count, remaining_count). *)

val register_lane_addon_shutdown : (unit -> unit) -> unit
(** Stash the Lane Add-on native detach for {!run_lane_addon_shutdown}.
    Last writer wins, as with {!register_keeper_shutdown}. *)

val run_lane_addon_shutdown : unit -> unit
(** Run the registered Lane Add-on native detach, or log that none is
    registered. The HTTP server runs it alongside {!run_all}, under the cleanup
    timeout from the start of the phase. *)

val register_hive_usage_send : (unit -> unit) -> unit
(** Stash the last send of the Hive usage report for {!hive_usage_send}. Last
    writer wins, as with {!register_keeper_shutdown}. *)

val hive_usage_send : unit -> (unit -> unit) option
(** The last send of the Hive usage report; [None] while usage reporting is
    off. The HTTP server runs it alongside {!run_all} under the cleanup
    timeout, from the start of the phase. It is not a {!Shutdown.register}
    hook: those run only after the Keeper owners have stopped. *)

val run_all : clock:_ Eio.Time.clock -> cleanup_timeout_s:(unit -> float) -> unit
(** Run the shutdown sequence in order:

    1. Stop the registered Keeper owners (if any)
       under cancellation protection and without a timeout. The server switch
       cannot be cancelled before their original terminal persistence
       attempts finish. The process deadline remains the backstop for a stuck drain.
    2. Close every SSE client via [Sse.close_all_clients].
    3. Run the hooks registered with {!Shutdown.register}.
    4. Clear [Client_registry_eio] session caches.
    5. Best-effort purge of transient files under [<workspace>/.masc/tmp/]
       for the workspace the process adopted ({!Adopted_workspace}).
       Bounded by an inspect-budget (500 files) and a wall-time
       budget (250ms) so the synchronous Eio shutdown phase cannot
       overrun the configured force timeout. Per-file errors are
       logged and ignored; durable JSONL state and lock files
       outside [tmp/] are never touched.

    [cleanup_timeout_s] is asked when the first step has ended and covers the
    others. When it is over, the running step is cut, the ones after it are
    left out and [Eio.Time.Timeout] is raised.

    Each step's elapsed time and (where applicable) the count of
    affected resources are logged. [Eio.Cancel.Cancelled] is re-raised with
    its original backtrace so the parent fiber observes the
    cancel cleanly. *)
