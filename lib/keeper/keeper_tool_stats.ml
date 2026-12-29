(* See keeper_tool_stats.mli. *)

let dashboard_surface = "/api/v1/keepers/:name/tool-stats"
let default_window_hours = 24
let max_window_hours = 168
let clamp_window_hours hours = hours |> max 1 |> min max_window_hours

type t =
  { keeper : string
  ; window_hours : int
  ; total_entries : int
  ; latest_ts : float option
  ; latest_age_s : float option
  ; health : string
  ; stale_reason : string
  ; coverage_gaps : Yojson.Safe.t list
  ; read_issues : Trajectory_tool_activity.read_issue list
  ; conflicting_executions : int
  ; tools : Trajectory_tool_activity.tool_stat list
  ; timeline : Trajectory_tool_activity.hourly_bucket list
  ; durable_store : string
  }

let recent_coverage_gap_count = 32

let read ~masc_root ~keeper_name ~window_hours =
  let now = Time_compat.now () in
  let cutoff hours = now -. (float_of_int hours *. Masc_time_constants.hour) in
  let { Trajectory_tool_activity.tools; timeline; latest_ts; issues = read_issues
      ; conflicting_executions; partial_read } =
    Trajectory_tool_activity.read
      ~masc_root
      ~keeper_name
      ~since:(cutoff window_hours)
      ~retain_since:(cutoff max_window_hours)
  in
  let total_entries =
    List.fold_left
      (fun count (tool : Trajectory_tool_activity.tool_stat) -> count + tool.call_count)
      0
      tools
  in
  let latest_age_s =
    Option.map (fun ts -> max 0.0 (Time_compat.now () -. ts)) latest_ts
  in
  let coverage_gaps =
    Telemetry_coverage_gap.read_recent ~masc_root ~n:recent_coverage_gap_count
    |> List.filter (fun gap ->
      String.equal
        (Safe_ops.json_string ~default:"" "dashboard_surface" gap)
        dashboard_surface
      &&
      match Safe_ops.json_string_opt "keeper_name" gap with
      | Some gap_keeper -> String.equal gap_keeper keeper_name
      | None -> true)
  in
  let latest_gap =
    match List.rev coverage_gaps with
    | [] -> None
    | gap :: _ -> Some gap
  in
  let health, stale_reason =
    if partial_read then "coverage_gap", "trajectory_read_incomplete"
    else Keeper_status_runtime.keeper_tool_call_source_health
      ~gap:
        (Option.map
           (fun gap ->
              ( Safe_ops.json_float_opt "ts" gap
              , Safe_ops.json_string ~default:"coverage_gap" "stale_reason" gap ))
           latest_gap)
      ~latest_ts
      ~latest_age_s
      ~freshness_slo_s:Dashboard_tool_source_freshness.tool_call_freshness_slo_s
  in
  { keeper = keeper_name
  ; window_hours
  ; total_entries
  ; latest_ts
  ; latest_age_s
  ; health
  ; stale_reason
  ; coverage_gaps
  ; read_issues
  ; conflicting_executions
  ; tools
  ; timeline
  ; durable_store = Trajectory.trajectories_dir masc_root keeper_name
  }
;;

let to_json t =
  `Assoc
    [ "keeper", `String t.keeper
    ; "window_hours", `Int t.window_hours
    ; "total_entries", `Int t.total_entries
    ; "source", `String "trajectory_tool_call"
    ; ( "producer"
      , `String
          "keeper_hooks_agent_core.post_tool_use|mcp_server_eio_call_tool.runtime_mcp" )
    ; "durable_store", `String t.durable_store
    ; "dashboard_surface", `String dashboard_surface
    ; ( "freshness_slo_s"
      , `Float Dashboard_tool_source_freshness.tool_call_freshness_slo_s )
    ; "latest_ts_unix", Json_encode.float_opt t.latest_ts
    ; ( "latest_ts_iso"
      , match t.latest_ts with
        | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts)
        | None -> `Null )
    ; "latest_age_s", Json_encode.float_opt t.latest_age_s
    ; "health", `String t.health
    ; "stale_reason", if t.stale_reason = "" then `Null else `String t.stale_reason
    ; "coverage_gaps", `List t.coverage_gaps
    ; "read_issues", `List (List.map Trajectory_tool_activity.read_issue_to_json t.read_issues)
    ; "conflicting_executions", `Int t.conflicting_executions
    ; "tools", `List (List.map Trajectory_tool_activity.tool_stat_to_json t.tools)
    ; "timeline", `List (List.map Trajectory_tool_activity.hourly_bucket_to_json t.timeline)
    ]
;;
