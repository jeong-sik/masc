
(** Standard SWR cache TTL — 60 seconds. Used by most dashboard
    endpoints for stale-while-revalidate caching. *)
let standard_cache_ttl_s = 60.0

(** Keeper freshness SLO — 5 minutes. Data older than this is
    reported as stale in keeper tool-stats and tool-calls. *)
let freshness_slo_s = Dashboard_tool_source_freshness.tool_call_freshness_slo_s

(** Live cache TTL — 30 seconds. Frequently-changing data such as
    active keeper state and agent status. *)
let live_cache_ttl_s = 30.0

(** Realtime cache TTL — 15 seconds. Near-realtime feeds where
    staleness is immediately visible. *)
let realtime_cache_ttl_s = 15.0

let invalidate_planning_projections ?base_path () =
  Graphql_api.invalidate_planning_cache ?base_path ()
;;

(* Every cached projection of the board store. A board write drops all of
   them so the SSE-triggered refetch reads the write instead of the
   previous projection for the rest of the TTL. *)
let board_projection_cache_prefixes =
  [ "board:list:"; "board:hearths:" ]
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
