let dashboard_request_timeout_s = 30.0

(** Standard SWR cache TTL — 60 seconds. Used by most dashboard
    endpoints for stale-while-revalidate caching. *)
let standard_cache_ttl_s = 60.0

let workspace_memory_inventory_cache_key ~base_path =
  "workspace_memory_inventory:" ^ base_path
;;

let workspace_memory_ledger_cache_key ~base_path =
  "workspace_memory_ledger:" ^ base_path
;;

(** Keeper freshness SLO — 5 minutes. Data older than this is
    reported as stale in keeper tool-stats and tool-calls. *)
let freshness_slo_s = Dashboard_tool_source_freshness.tool_call_freshness_slo_s

(** Config cache TTL — 30 seconds. Feature flags and provider rollups
    that change infrequently. *)
let config_cache_ttl_s = 30.0

(** Live cache TTL — 30 seconds. Frequently-changing data such as
    active keeper state and agent status. *)
let live_cache_ttl_s = 30.0

(** Realtime cache TTL — 15 seconds. Near-realtime feeds where
    staleness is immediately visible. *)
let realtime_cache_ttl_s = 15.0

(** Shared dashboard projection cache TTL — 120 seconds. *)
let dashboard_projection_cache_ttl_s = 120.0

let invalidate_planning_projections ?base_path () =
  Graphql_api.invalidate_planning_cache ?base_path ()
;;

(* Every cached projection of the board store. A board write drops all of
   them so the SSE-triggered refetch reads the write instead of the
   previous projection for the rest of the TTL. *)
let board_projection_cache_prefixes =
  [ "board:memory:"; "board:list:"; "board:chains:"; "board:hearths:" ]
;;

let invalidate_board_projections () =
  List.iter Dashboard_cache.invalidate_prefix board_projection_cache_prefixes
;;

(* The directory the cached state actually lives in, so the cache is
   partitioned exactly like the store it caches. A constant partition once let
   a scope switch serve the previous workspace's projection (#24504). *)
let cache_partition_of_base_path ~base_path = Common.masc_dir_from_base_path ~base_path

let cache_partition_segment (config : Workspace.config) =
  cache_partition_of_base_path ~base_path:config.base_path
;;

let partition_cache_key ~partition prefix suffix =
  Printf.sprintf "%s:%s:%s" prefix partition suffix
;;

let dashboard_cache_key (config : Workspace.config) prefix suffix =
  partition_cache_key ~partition:(cache_partition_segment config) prefix suffix
;;

let dashboard_query_cache_value_json = function
  | Some raw ->
    let value = String.trim raw in
    if value = "" then `Null else `String value
  | None -> `Null
;;

let dashboard_query_cache_suffix fields =
  `List
    (List.map
       (fun (key, value) ->
         `List [ `String key; dashboard_query_cache_value_json value ])
       fields)
  |> Yojson.Safe.to_string
;;

let dashboard_query_cache_key config prefix fields =
  dashboard_cache_key config prefix (dashboard_query_cache_suffix fields)
;;

let ide_file_activity_cache_prefix ~base_path =
  partition_cache_key
    ~partition:(cache_partition_of_base_path ~base_path)
    "ide_file_activity" ""
;;

let ide_file_activity_cache_key ~base_path fields =
  ide_file_activity_cache_prefix ~base_path ^ dashboard_query_cache_suffix fields
;;

let invalidate_ide_file_activity ~base_path =
  Dashboard_cache.invalidate_prefix (ide_file_activity_cache_prefix ~base_path)
;;

(* Keyed by base path rather than config: the schedule store's change observer
   is handed only the base path of the workspace it wrote. [active_only] is
   the one selector that is cached: it has two values, so it adds one key per
   workspace rather than one per caller. *)
let scheduled_automation_cache_key ~base_path ~active_only =
  partition_cache_key
    ~partition:(cache_partition_of_base_path ~base_path)
    "scheduled_automation"
    (dashboard_query_cache_suffix
       (if active_only then [ "active_only", Some "true" ] else []))
;;

(* The cached schedule lists carry the schedule runner's status and its holds,
   and the runner changes both on every tick. Cached for [live_cache_ttl_s]
   alone, a page would keep saying [ok] for that long after a tick failed,
   so the runner loop drops them each time a tick's outcome is on record
   (#38411). *)
let invalidate_scheduled_automation ~base_path =
  List.iter
    (fun active_only ->
       Dashboard_cache.invalidate (scheduled_automation_cache_key ~base_path ~active_only))
    [ false; true ]
;;
