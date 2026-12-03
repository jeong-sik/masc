(** Cache key, timeout, and projection diagnostics for dashboard HTTP core. *)

val dashboard_request_timeout_s : float
val standard_cache_ttl_s : float

val workspace_memory_inventory_cache_key : base_path:string -> string
(** The inventory's read and commit invalidation share this exact cache key. *)

val workspace_memory_ledger_cache_key : base_path:string -> string
(** The ledger view's read and commit invalidation share this exact cache key. *)

val deep_surface_cache_ttl_s : float
val shell_surface_cache_ttl_s : float
val freshness_slo_s : float
val config_cache_ttl_s : float
val live_cache_ttl_s : float
val realtime_cache_ttl_s : float
val dashboard_projection_cache_ttl_s : float

val planning_cache_prefix : string
(** Prefix of the default Planning response key, also reported on timeout. *)

val planning_cache_key : base_path:string -> string
val work_planning_cache_key : base_path:string -> string
val invalidate_planning_projections : ?base_path:string -> unit -> unit
(** Drop both views for the given workspace. The Task mutation hook has no
    workspace argument and drops both families across all workspaces. *)

val invalidate_board_projections : unit -> unit
(** Drop every cached board projection. Called on each board write so the
    next read, including the one the [notifications/board] SSE event
    triggers in the dashboard, computes from the store. *)
val shell_warmed : bool Atomic.t
val shell_warming : bool Atomic.t
val last_good_shell : Yojson.Safe.t Atomic.t
val last_good_shell_light : Yojson.Safe.t Atomic.t

val with_dashboard_timeout :
  clock:_ Eio.Time.clock -> (unit -> Yojson.Safe.t) -> Yojson.Safe.t

val dashboard_cache_key : Workspace.config -> string -> string -> string
val dashboard_query_cache_key :
  Workspace.config -> string -> (string * string option) list -> string

val tool_metrics_series_cache_key :
  Workspace.config -> (string * string option) list -> string
val invalidate_tool_metrics_series : base_path:string -> unit
(** The series route and after-write/deadline consumers share this key
    family. Invalidation drops every filter/window for the owning workspace,
    including an in-flight old computation, before publishing a change. *)

val ide_file_activity_cache_key :
  base_path:string -> (string * string option) list -> string
val invalidate_ide_file_activity : base_path:string -> unit
(** The scoped IDE file reader and tool-ledger commit notifications share
    this cache family. No unrelated workspace or query family is dropped. *)

val scheduled_automation_cache_key : base_path:string -> active_only:bool -> string
(** The key a cached schedule list of [GET /api/v1/dashboard/scheduled-automation]
    is kept under, for the workspace at [base_path]: the fleet list (no
    selector) with [active_only:false], the active-only list with
    [active_only:true]. A target-scoped page, a cursor page and an exact
    lookup are not cached. *)

val invalidate_scheduled_automation : base_path:string -> unit
(** Drop both cached schedule lists. The schedule runner loop calls it
    after every tick it records, so the list's runner status and holds are the
    newest tick's rather than up to {!live_cache_ttl_s} older. While no tick is
    recorded, a hung one included, the list can still trail the runner by that
    long. The schedule store's change observer calls it before it enqueues
    each write's invalidation, so a reader that answers
    [schedule_store_invalidated] reads the write. *)

val with_projection_diagnostics :
  surface:string ->
  started_at:float ->
  extra:(string * Yojson.Safe.t) list ->
  Yojson.Safe.t ->
  Yojson.Safe.t
(** Refresh generated timing/extra metadata while retaining the producer's
    existing diagnostic fields. [read_completeness] and [read_error] belong
    only to the original read: metadata [extra] cannot replace or invent
    them. Other metadata keys take precedence over an existing value. Emits
    one [projection_diagnostics] member with unique field names; does not
    infer an absent read outcome. [payload_bytes] is the compact serialized
    byte length of the input JSON before refreshed diagnostics are attached,
    with the ordinary Yojson writer's rejection behavior. *)
