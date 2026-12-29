open Server_dashboard_http_keeper_runtime_lens_swimlane

module Batch = Agent_core.Tool_contract.Batch_id
module By_batch = Map.Make (String)
module Executions = Set.Make (String)

type t =
  { edges : Yojson.Safe.t list
  ; groups : Yojson.Safe.t list
  ; gaps : Server_dashboard_http_keeper_runtime_lens_swimlane.runtime_lens_gap list
  ; status : string
  ; coverage : Yojson.Safe.t
  }

type call =
  { batch : string
  ; turn : int
  ; index : int
  ; size : int
  ; planned : int
  ; execution : string
  ; outcome : Tool_result.recorded_call_outcome
  ; at : string
  }

type observation = Lifecycle | Unattributed | Observed of call

(* Keep only schedule, identity and outcome. In particular the input,
   response text and tool metadata do not belong in a clock edge. *)
let observe json =
  let string = Json_util.get_string_nonempty json and int = Json_util.get_int json in
  match Option.bind (string "record_kind") Keeper_tool_call_row.record_kind_of_string with
  | Some Lifecycle_event -> Lifecycle
  | None -> Unattributed
  | Some Tool_call ->
    match Option.bind (string "batch_id") Batch.of_string,
          int "turn", int "batch_index", int "batch_size", int "planned_index",
          string "execution_id", string "physical_execution_id", Json_util.get_float json "ts" with
    | Some batch, Some turn, Some index, Some size, Some planned,
      Some execution, Some physical, Some ts
      when turn >= 0 && index >= 0 && size > 0 && planned >= 0
           && String.equal physical execution && Float.is_finite ts ->
      Observed
        { batch = Batch.to_string batch; turn; index; size; planned; execution
        ; outcome = Tool_result.recorded_call_outcome json
        ; at = Masc_domain.iso8601_of_unix_seconds ts }
    | _ -> Unattributed
;;

let event = "tool_call_recorded"
let status_of call = Tool_result.recorded_call_outcome_to_string call.outcome
let edge_id call = call.batch ^ ":" ^ call.execution
let execution_ids = List.map (fun call -> call.execution)
let lane = lane_to_string Lane_tool_runtime

let edge ~trace_id ~keeper_turn_id call =
  `Assoc
    [ "edge_id", `String (edge_id call); "lane", `String lane
    ; "trace_id", `String trace_id; "keeper_turn_id", `Int keeper_turn_id
    ; "agent_core_turn_count", `Int call.turn; "observed_at", `String call.at
    ; "source_clock", `String (Keeper_runtime_manifest.source_clock_to_string Wall)
    ; "tool_batch_id", `String call.batch; "execution_id", `String call.execution
    ; "batch_index", `Int call.index; "batch_size", `Int call.size
    ; "planned_index", `Int call.planned; "event", `String event
    ; "status", `String (status_of call); "causality_verified", `Bool false
    ; "causality_driven", `Bool false ]
;;

let terminal call =
  match call.outcome with
  | Tool_result.Recorded_succeeded | Recorded_failed -> true
  | Recorded_deferred | Recorded_unsettled | Recorded_malformed -> false
;;

let group ~complete (first, others) =
  let calls = first :: List.rev others in
  let n = List.length calls in
  let consistent call =
    call.size = first.size && call.index = first.index && call.turn = first.turn
  in
  let positions = List.map (fun call -> call.planned) calls |> List.sort_uniq Int.compare in
  let closed =
    complete && n = first.size && List.length positions = n
    && List.for_all (fun call -> consistent call && terminal call) calls
  in
  let last = match others with [] -> first | latest :: _ -> latest in
  let strings = Json_encode.string_list in
  closed,
  `Assoc
    [ "group_type", `String "tool_batch"; "group_id", `String first.batch
    ; "edge_count", `Int n; "expected_count", `Int first.size
    ; "edge_ids", strings (List.map edge_id calls); "execution_ids", strings (execution_ids calls)
    ; "lanes", strings [lane]; "events", strings [event]
    ; "statuses", strings (List.map status_of calls |> List.sort_uniq String.compare)
    ; "first_observed_at", `String first.at; "last_observed_at", `String last.at
    ; "closed", `Bool closed; "terminal_events", strings (if closed then [event] else [])
    ; "parent_event_ids", `List []; "caused_by", `List []
    ; "event_bus_event_count", `Int 0; "event_bus_payload_kinds", `List [] ]
;;

let gap code =
  { code; severity = "warn"; lane = Lane_tool_runtime; detail = None }
;;

let from_window ~trace_id ~keeper_turn_id (window : Keeper_tool_call_index.window) =
  let calls, unknown =
    List.fold_left (fun (calls, missing) row ->
      match observe row with
      | Lifecycle -> calls, missing
      | Unattributed -> calls, missing + 1
      | Observed call -> call :: calls, missing) ([], 0) window.entries
  in
  let calls = List.rev calls in
  let repeated = Executions.cardinal (Executions.of_list (execution_ids calls)) <> List.length calls in
  let complete = not window.truncated && unknown = 0 && not repeated in
  let batches, keys =
    List.fold_left (fun (batches, keys) call ->
      match By_batch.find_opt call.batch batches with
      | None -> By_batch.add call.batch (call, []) batches, call.batch :: keys
      | Some (first, earlier) -> By_batch.add call.batch (first, call :: earlier) batches, keys)
      (By_batch.empty, []) calls
  in
  let closed, groups =
    List.rev_map (fun id -> group ~complete (By_batch.find id batches)) keys |> List.split
  in
  let status, gaps =
    if not complete then "partial", [gap "tool_batch_evidence_partial"]
    else if List.exists not closed then "open", [gap "tool_batch_open"]
    else if calls = [] then "not_observed", []
    else "settled", []
  in
  { edges = List.map (edge ~trace_id ~keeper_turn_id) calls; groups; gaps; status
  ; coverage = `Assoc [ "scope", `String "selected_turn"; "keeper_turn_id", `Int keeper_turn_id
                      ; "truncated", `Bool window.truncated; "unattributed", `Int unknown
                      ; "duplicate_execution", `Bool repeated
                      ; "ledger_from", Json_encode.float_opt window.ledger_from ] }
;;

let read ~config ~keeper_name ~trace_id ~keeper_turn_id =
  match keeper_turn_id with
  | None -> { edges = []; groups = []; gaps = []; status = "not_observed"; coverage = `Null }
  | Some keeper_turn_id ->
    let store = Dated_jsonl.open_store
        (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls) in
    match Keeper_tool_call_index.rows_for_turn ~store ~keeper_name ~trace_id ~keeper_turn_id
            ~limit:Keeper_tool_call_view.max_limit with
    | Ok window -> from_window ~trace_id ~keeper_turn_id window
    | Error _ ->
      { edges = []; groups = []; gaps = [gap "tool_call_log_unavailable"]
      ; status = "unavailable"; coverage = `Null }
;;
