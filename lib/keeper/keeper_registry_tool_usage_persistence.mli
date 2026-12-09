(** Disk persistence for per-keeper tool-usage counters. *)

(** Where a keeper's counters are kept: [keepers/tool_usage/<name>.json]. *)
val tool_usage_path : base_path:string -> string -> string

(** Flush in-memory tool usage stats to disk for persistence across restarts.
    Reads the keeper entry via [Keeper_registry.get]; writes JSON atomically.
    Increments [masc_keeper_tool_usage_flush_failures_total] on I/O failure. *)
val flush : base_path:string -> string -> unit

(** Mark a keeper as needing a flush. Called on every tool use instead
    of [flush], avoiding disk I/O in the hot path. *)
val mark_dirty_for_base_path :
  base_path:Keeper_registry_types.Registry_base_path.t -> string -> unit

(** Flush all keepers in the dirty set. Called by the background fiber. *)
val flush_all_dirty : unit -> unit

(** Restore tool usage stats from disk after keeper re-registration.
    Reads JSON from [tool_usage_path]; replays each entry via
    [Keeper_registry.set_tool_usage_entry]. *)
val restore : base_path:string -> string -> unit

(** Restore persisted usage while [expected]'s launch transaction owns the
    lifecycle reservation. The replay is exact to that registry lane and uses
    [token] as its mutation authority. *)
val restore_for_lifecycle :
  Keeper_lifecycle_reservation.token -> Keeper_registry.registry_entry -> unit
