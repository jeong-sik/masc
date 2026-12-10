type turn_point =
  { ts_unix : float
  ; trace_id : string
  ; channel : Keeper_world_observation.keeper_cycle_channel
  ; message_count : int option
  ; usage : Yojson.Safe.t
  ; latency_ms : int
  ; cost_usd : float option
  ; prompt_fingerprint : Yojson.Safe.t
  ; prompt : Yojson.Safe.t
  ; ctx_composition : Yojson.Safe.t
  ; runtime : Yojson.Safe.t
  ; work_kind : string
  ; tool_call_count : int
  ; tools_used : string list
  ; inference_telemetry : Yojson.Safe.t
  }

type summary =
  { sample_points : int
  ; turn_points : int
  ; heartbeat_points : int
  ; proactive_points : int
  ; tool_call_count : int
  ; top_work_kinds : (string * int) list
  ; top_tools : (string * int) list
  }

type t =
  { series : turn_point list
  ; summary : summary
  }

module Count_map = Map.Make (String)

let top_count_limit = 5

(* A blank name is not counted. *)
let count_map_incr (map : int Count_map.t) (key : string) : int Count_map.t =
  let key = String.trim key in
  if String.equal key ""
  then map
  else (
    let current = Option.value ~default:0 (Count_map.find_opt key map) in
    Count_map.add key (current + 1) map)
;;

let top_counts (map : int Count_map.t) : (string * int) list =
  map
  |> Count_map.bindings
  |> List.sort (fun (name_a, count_a) (name_b, count_b) ->
    let by_count = Int.compare count_b count_a in
    if by_count <> 0 then by_count else String.compare name_a name_b)
  |> Keeper_types_profile.take top_count_limit
;;

type accumulator =
  { sample_points : int
  ; tool_call_count : int
  ; turn_points : int
  ; heartbeat_points : int
  ; proactive_points : int
  }

let empty_accumulator =
  { sample_points = 0
  ; tool_call_count = 0
  ; turn_points = 0
  ; heartbeat_points = 0
  ; proactive_points = 0
  }
;;

let member key source =
  match Json_util.assoc_member_opt key source with
  | Some value -> value
  | None -> `Null
;;

(* The Turn row's required fields, all or none. *)
let turn_point_of_json json : turn_point option =
  match
    ( Safe_ops.json_float_opt "ts_unix" json
    , Safe_ops.json_string_nonempty_opt "trace_id" json
    , Safe_ops.json_int_opt "latency_ms" json
    , Safe_ops.json_int_opt "tool_call_count" json
    , Json_util.json_string_list_member_strict "tools_used" json
    , Keeper_unified_metrics.work_kind_of_json json
    , Option.bind
        (Safe_ops.json_string_opt "channel" json)
        Keeper_world_observation.channel_of_string )
  with
  | ( Some ts_unix
    , Some trace_id
    , Some latency_ms
    , Some tool_call_count
    , Some tools_used
    , Some work_kind
    , Some channel ) ->
    Some
      { ts_unix
      ; trace_id
      ; channel
      ; message_count = Safe_ops.json_int_opt "message_count" json
      ; usage = member "usage" json
      ; latency_ms
      ; cost_usd = Safe_ops.json_float_opt "cost_usd" json
      ; prompt_fingerprint = member "prompt_fingerprint" json
      ; prompt = member "prompt" json
      ; ctx_composition = member "ctx_composition" json
      ; runtime = member "runtime" json
      ; work_kind
      ; tool_call_count
      ; tools_used
      ; inference_telemetry =
          json
          |> member "inference_telemetry"
          |> Keeper_hooks_agent_core.redact_inference_telemetry_json
      }
  | _ -> None
;;

let of_rows (parsed_metrics : Yojson.Safe.t list) : t =
  let accumulator, work_kind_counts, tool_counts, points_rev =
    List.fold_left
      (fun ((accumulator : accumulator), work_kinds, tools, points) json ->
         match Keeper_metrics_record.kind_of_json json with
         | None -> accumulator, work_kinds, tools, points
         | Some Keeper_metrics_record.Heartbeat ->
           (match
              Safe_ops.json_float_opt "ts_unix" json, Safe_ops.json_string_opt "channel" json
            with
            | Some _, Some "heartbeat" ->
              ( { accumulator with
                  sample_points = accumulator.sample_points + 1
                ; heartbeat_points = accumulator.heartbeat_points + 1
                }
              , work_kinds
              , tools
              , points )
            | _ -> accumulator, work_kinds, tools, points)
         | Some Keeper_metrics_record.Turn ->
           (match turn_point_of_json json with
            | None -> accumulator, work_kinds, tools, points
            | Some point ->
              let accumulator =
                { accumulator with
                  sample_points = accumulator.sample_points + 1
                ; turn_points =
                    (accumulator.turn_points
                     +
                     match point.channel with
                     | Keeper_world_observation.Reactive -> 1
                     | Keeper_world_observation.Scheduled_autonomous -> 0)
                ; proactive_points =
                    (accumulator.proactive_points
                     + if Keeper_world_observation.is_autonomous point.channel then 1 else 0)
                ; tool_call_count = accumulator.tool_call_count + point.tool_call_count
                }
              in
              ( accumulator
              , count_map_incr work_kinds point.work_kind
              , List.fold_left count_map_incr tools point.tools_used
              , point :: points )))
      (empty_accumulator, Count_map.empty, Count_map.empty, [])
      parsed_metrics
  in
  { series = List.rev points_rev
  ; summary =
      { sample_points = accumulator.sample_points
      ; turn_points = accumulator.turn_points
      ; heartbeat_points = accumulator.heartbeat_points
      ; proactive_points = accumulator.proactive_points
      ; tool_call_count = accumulator.tool_call_count
      ; top_work_kinds = top_counts work_kind_counts
      ; top_tools = top_counts tool_counts
      }
  }
;;

type read =
  { window : t
  ; scanned_rows : int
  ; skipped_rows : int
  }

type read_failure =
  | Store_unavailable of string
  | Projection_disagrees

let scan (config : Workspace.config) ~keeper_name =
  try
    Keeper_status_metrics.newest_metrics_lines_result config ~keeper_name
    |> Result.map (fun lines ->
      ( List.length lines
      , List.filter_map (fun line -> Result.to_option (Dated_jsonl.parse_line line)) lines ))
    |> Result.map_error (fun error ->
      Store_unavailable (Dated_jsonl.read_error_to_string error))
  with
  | Sys_error detail -> Error (Store_unavailable detail)
  | Unix.Unix_error (cause, operation, path) ->
    Error
      (Store_unavailable
         (Printf.sprintf "%s %s: %s" operation path (Unix.error_message cause)))
;;

let read (config : Workspace.config) ~keeper_name =
  match scan config ~keeper_name with
  | Error failure -> Error failure
  | Ok (scanned_rows, parsed_metrics) ->
    let window = of_rows parsed_metrics in
    let accepted_rows = window.summary.sample_points in
    (* The window counts accepted turns and heartbeats. Comparing that count
       with the rows the store handed back keeps malformed and retired rows
       visible as skipped. *)
    if accepted_rows <= scanned_rows
    then Ok { window; scanned_rows; skipped_rows = scanned_rows - accepted_rows }
    else Error Projection_disagrees
;;
