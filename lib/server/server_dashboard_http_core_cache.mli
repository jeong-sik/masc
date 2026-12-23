(** Cache keys and lifetimes for the dashboard HTTP reads. *)

val standard_cache_ttl_s : float

val freshness_slo_s : float
val live_cache_ttl_s : float
val realtime_cache_ttl_s : float

val invalidate_planning_projections : ?base_path:string -> unit -> unit
(** Invalidate the GraphQL [Query.planning] snapshot cache for the given
    workspace (or across all workspaces when omitted, as on Task mutations). *)

val invalidate_board_projections : unit -> unit
(** Drop every cached board projection. Called on each board write so the
    next read, including the one the [notifications/board] SSE event
    triggers in the dashboard, computes from the store. *)

val dashboard_cache_key : Workspace.config -> string -> string -> string
val dashboard_query_cache_key :
  Workspace.config -> string -> (string * string option) list -> string

val ide_file_activity_cache_key :
  base_path:string -> (string * string option) list -> string
val invalidate_ide_file_activity : base_path:string -> unit
(** The scoped IDE file reader and tool-ledger commit notifications share
    this cache family. No unrelated workspace or query family is dropped. *)
