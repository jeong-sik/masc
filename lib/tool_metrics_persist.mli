(** SQLite persistence for tool metrics.

    [.masc/tool-metrics.sqlite3] is the only durable copy. The in-memory
    {!Tool_metrics} value is a projection rebuilt from this database at
    startup. Writes are best-effort and never change a completed tool result.

    @since 2.108.0 — Issue #3280 *)

val enqueue : base_path:string -> ?caller:string -> Tool_result.result -> unit
(** Persist one completed tool invocation. This call writes directly to
    SQLite before returning; there is no process-local write queue. In an Eio
    fiber the write is made on a system thread and finishes even when the
    caller is cancelled. Storage
    failures are logged and counted, but do not raise into tool dispatch.
    WAL with [synchronous=NORMAL] preserves committed rows across process
    crashes; host power-loss durability is outside this contract.
    [base_path] is the workspace owner, retained unchanged in its after-write
    observation. The SQLite path is resolved from that owner here. [caller]
    is the Keeper that made the call, when there is one. When {!hydrate} has
    armed retention for [base_path], a call once the 24-hour maintenance
    interval has elapsed runs best-effort pruning and SQLite maintenance. *)

type hydrate_report = {
  loaded_records : int;
  pruned_records : int;
}

val hydrate :
  base_path:string ->
  retention_days:int ->
  (hydrate_report, string) result
(** Delete rows older than [retention_days], arm periodic 24-hour maintenance
    pruning for [base_path] when [retention_days > 0], then replace the
    in-memory aggregate with the retained rows. Call before installing live
    producers. *)

val reset_for_testing : unit -> unit
(** Close the cached database handle and clear periodic maintenance state.
    Tests must call this only after all concurrent users have stopped. *)

module For_testing : sig
  val maintenance_interval_s : float
  val maybe_run_maintenance : base_path:string -> now:float -> unit
end
