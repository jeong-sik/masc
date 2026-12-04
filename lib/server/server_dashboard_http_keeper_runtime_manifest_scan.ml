(** Runtime manifest scan state and reader for keeper runtime-trace responses.

    Split from {!Server_dashboard_http_keeper_api}; included back there so
    existing local call sites keep using the same names. *)

open Server_dashboard_http_keeper_api_types

type manifest_scan_diagnostic =
  | Unsupported_event_row of string
  | Invalid_manifest_row of string
  | Invalid_json_row of string

type runtime_manifest_scan =
  { path : string
  ; limit : int
  ; returned_rows : Keeper_runtime_manifest.t Queue.t
  ; event_counts : (string, int) Hashtbl.t
  ; total_rows : int
  ; has_terminal : bool
  ; terminal_row : Keeper_runtime_manifest.t option
  ; terminal_keeper_turn_ids : int list
  ; terminal_runtime_ids : string option list
  ; max_agent_core_turn_count : int option
  ; keeper_turn_ids : int list
  ; event_bus_count : int
  ; event_bus_correlation_ids : string list
  ; event_bus_run_ids : string list
  ; latest_provider_lane_decision : Yojson.Safe.t option
  ; latest_provider_lane_row : Keeper_runtime_manifest.t option
  ; latest_pre_dispatch_blocked_row : Keeper_runtime_manifest.t option
  ; payload_role_counts : (string, int) Hashtbl.t
  ; source_clock_counts : (string, int) Hashtbl.t
  ; context_injected_count : int
  ; latest_context_injected_row : Keeper_runtime_manifest.t option
  ; dag_edges : (string * string) list
  ; start_row : Keeper_runtime_manifest.t option
  ; window : (Keeper_log_history.extent, Keeper_log_history.page_error) result
  ; older_cursor : Keeper_log_history.cursor option
  ; unscoped_lines : Keeper_log_history.line list
  ; scanned_lines : int
  ; scan_line_limit : int
  ; scan_scope : string
  ; unsupported_event_counts : (string, int) Hashtbl.t
  ; unsupported_event_count : int
  ; unsupported_event_unattributed_count : int
  ; invalid_manifest_row_count : int
  ; invalid_json_row_count : int
  ; diagnostic_samples : manifest_scan_diagnostic Queue.t
  }

let runtime_manifest_tail_scan_min_lines = 1000
let runtime_manifest_tail_scan_max_lines = 6000
let runtime_manifest_tail_scan_multiplier = 24

let runtime_manifest_tail_scan_line_limit ~limit =
  max
    runtime_manifest_tail_scan_min_lines
    (min
       runtime_manifest_tail_scan_max_lines
       (limit * runtime_manifest_tail_scan_multiplier))
;;

let make_runtime_manifest_scan ~path ~limit ~scan_line_limit ~scan_scope =
  { path
  ; limit
  ; returned_rows = Queue.create ()
  ; event_counts = Hashtbl.create 17
  ; total_rows = 0
  ; has_terminal = false
  ; terminal_row = None
  ; terminal_keeper_turn_ids = []
  ; terminal_runtime_ids = []
  ; max_agent_core_turn_count = None
  ; keeper_turn_ids = []
  ; event_bus_count = 0
  ; event_bus_correlation_ids = []
  ; event_bus_run_ids = []
  ; latest_provider_lane_decision = None
  ; latest_provider_lane_row = None
  ; latest_pre_dispatch_blocked_row = None
  ; payload_role_counts = Hashtbl.create 17
  ; source_clock_counts = Hashtbl.create 17
  ; context_injected_count = 0
  ; latest_context_injected_row = None
  ; dag_edges = []
  ; start_row = None
  ; older_cursor = None
  ; unscoped_lines = []
  ; window = Ok Keeper_log_history.All_rows
  ; scanned_lines = 0
  ; scan_line_limit
  ; scan_scope
  ; unsupported_event_counts = Hashtbl.create 7
  ; unsupported_event_count = 0
  ; unsupported_event_unattributed_count = 0
  ; invalid_manifest_row_count = 0
  ; invalid_json_row_count = 0
  ; diagnostic_samples = Queue.create ()
  }

let push_bounded queue limit value =
  if limit > 0 then (
    Queue.push value queue;
    if Queue.length queue > limit then ignore (Queue.pop queue))

let queue_to_list queue =
  let values = ref [] in
  Queue.iter (fun value -> values := value :: !values) queue;
  List.rev !values

let increment_bounded_count table ~capacity key =
  match Hashtbl.find_opt table key with
  | Some current ->
    Hashtbl.replace table key (current + 1);
    true
  | None when Hashtbl.length table < capacity ->
    Hashtbl.add table key 1;
    true
  | None -> false
;;

let record_manifest_scan_diagnostic scan diagnostic =
  let scan =
    match diagnostic with
    | Unsupported_event_row event ->
      (* [increment_bounded_count] mutates the shared [unsupported_event_counts]
         table and reports whether the event fit under the capacity bound; the
         unattributed counter absorbs the ones that did not. *)
      let attributed =
        increment_bounded_count
          scan.unsupported_event_counts
          ~capacity:scan.limit
          event
      in
      { scan with
        unsupported_event_count = scan.unsupported_event_count + 1
      ; unsupported_event_unattributed_count =
          (if attributed
           then scan.unsupported_event_unattributed_count
           else scan.unsupported_event_unattributed_count + 1)
      }
    | Invalid_manifest_row _ ->
      { scan with invalid_manifest_row_count = scan.invalid_manifest_row_count + 1 }
    | Invalid_json_row _ ->
      { scan with invalid_json_row_count = scan.invalid_json_row_count + 1 }
  in
  push_bounded scan.diagnostic_samples scan.limit diagnostic;
  scan
;;

let sorted_count_rows table key_to_string =
  Hashtbl.fold
    (fun key count rows -> (key_to_string key, count) :: rows)
    table
    []
  |> List.sort (fun (left, _) (right, _) -> String.compare left right)
  |> List.map (fun (event, count) ->
    `Assoc [ "event", `String event; "count", `Int count ])
;;

let manifest_scan_diagnostic_to_json = function
  | Unsupported_event_row event ->
    `Assoc [ "kind", `String "unsupported_event"; "event", `String event ]
  | Invalid_manifest_row detail ->
    `Assoc [ "kind", `String "invalid_manifest_row"; "detail", `String detail ]
  | Invalid_json_row detail ->
    `Assoc [ "kind", `String "invalid_json_row"; "detail", `String detail ]
;;

let runtime_manifest_scan_diagnostics_schema =
  "keeper.runtime_manifest_scan_diagnostics.v1"
;;

let all_retained_rows_read scan =
  match scan.window with Ok Keeper_log_history.All_rows -> true | Ok (Earlier_rows | Continued_page) | Error _ -> false
;;

let manifest_total_rows_exact scan =
  all_retained_rows_read scan && scan.invalid_json_row_count = 0
  && scan.invalid_manifest_row_count = 0 && scan.unsupported_event_count = 0
;;

let runtime_manifest_scan_diagnostics_json scan =
  `Assoc
    [ "schema", `String runtime_manifest_scan_diagnostics_schema
    ; "window", `String (match scan.window with
        | Ok Keeper_log_history.All_rows -> "all_retained_rows"
        | Ok Earlier_rows -> "earlier_rows_omitted"
        | Ok Continued_page -> "historical_page"
        | Error _ -> "unavailable")
    ; "storage_error", (match scan.window with
        | Error (Keeper_log_history.Read_error detail) -> `String detail
        | Ok _ | Error (Invalid_cursor | Source_changed) -> `Null)
    ; "unsupported_event_count", `Int scan.unsupported_event_count
    ; ( "unsupported_event_counts"
      , `List (sorted_count_rows scan.unsupported_event_counts Fun.id) )
    ; ( "unsupported_event_unattributed_count"
      , `Int scan.unsupported_event_unattributed_count )
    ; "invalid_manifest_row_count", `Int scan.invalid_manifest_row_count
    ; "invalid_json_row_count", `Int scan.invalid_json_row_count
    ; ( "samples"
      , `List
          (List.map
             manifest_scan_diagnostic_to_json
             (queue_to_list scan.diagnostic_samples)) )
    ]
;;

let increment_event_count scan event =
  let key = Keeper_runtime_manifest.event_kind_to_string event in
  let current = Option.value (Hashtbl.find_opt scan.event_counts key) ~default:0 in
  Hashtbl.replace scan.event_counts key (current + 1)

let runtime_manifest_scan_event_count scan event =
  let key = Keeper_runtime_manifest.event_kind_to_string event in
  Option.value (Hashtbl.find_opt scan.event_counts key) ~default:0

let max_int_opt current value =
  match current with
  | None -> Some value
  | Some existing -> Some (max existing value)

let update_runtime_manifest_scan scan (row : Keeper_runtime_manifest.t) =
  push_bounded scan.returned_rows scan.limit row;
  increment_event_count scan row.Keeper_runtime_manifest.event;
  let scan = { scan with total_rows = scan.total_rows + 1 } in
  let scan =
    match
       let decision = row.Keeper_runtime_manifest.decision in
       let clock_refs = Json_util.assoc_member_opt "clock_refs" decision in
       match clock_refs with
       | Some (`Assoc _ as refs) ->
         let event_id = Json_util.get_string refs "event_id" in
         let parent_event_id = Json_util.get_string refs "parent_event_id" in
         (match event_id, parent_event_id with
          | Some eid, Some peid -> Some (peid, eid)
          | _ -> None)
      | None | Some _ -> None
    with
    | Some edge -> { scan with dag_edges = edge :: scan.dag_edges }
    | None -> scan
  in
  (match
     Json_util.assoc_member_opt "payload_role" row.Keeper_runtime_manifest.decision
   with
   | Some (`String role) ->
     let current =
       match Hashtbl.find_opt scan.payload_role_counts role with
       | Some value -> value
       | None -> 0
     in
     Hashtbl.replace scan.payload_role_counts role (current + 1)
   | _ -> ());
  let source_clock =
    let fallback =
      row.Keeper_runtime_manifest.event
      |> Keeper_runtime_manifest.source_clock_of_event
      |> Keeper_runtime_manifest.source_clock_to_string
    in
    let clock_refs =
      Json_util.assoc_member_opt "clock_refs" row.Keeper_runtime_manifest.decision
    in
    match clock_refs with
    | Some (`Assoc _ as refs) ->
      (match Json_util.get_string refs "source_clock" with
       | Some clock -> (
         match Keeper_runtime_manifest.source_clock_of_string clock with
         | Some valid -> Keeper_runtime_manifest.source_clock_to_string valid
         | None -> fallback)
       | None -> fallback)
    | _ -> fallback
  in
  let current =
    match Hashtbl.find_opt scan.source_clock_counts source_clock with
    | Some value -> value
    | None -> 0
  in
  Hashtbl.replace scan.source_clock_counts source_clock (current + 1);
  let scan =
    match row.Keeper_runtime_manifest.keeper_turn_id with
    | Some value -> { scan with keeper_turn_ids = value :: scan.keeper_turn_ids }
    | None -> scan
  in
  let scan =
    match row.Keeper_runtime_manifest.agent_core_turn_count with
    | Some value ->
      { scan with
        max_agent_core_turn_count =
          max_int_opt scan.max_agent_core_turn_count value
      }
    | None -> scan
  in
  match row.Keeper_runtime_manifest.event with
  | Keeper_runtime_manifest.Turn_finished ->
    let scan =
      { scan with
        has_terminal = true
      ; terminal_row = Some row
      ; terminal_runtime_ids =
          row.Keeper_runtime_manifest.runtime_id :: scan.terminal_runtime_ids
      }
    in
    (match row.Keeper_runtime_manifest.keeper_turn_id with
     | Some value ->
       { scan with
         terminal_keeper_turn_ids = value :: scan.terminal_keeper_turn_ids
       }
     | None -> scan)
  | Keeper_runtime_manifest.Provider_lane_resolved ->
    { scan with
      latest_provider_lane_decision = Some row.Keeper_runtime_manifest.decision
    ; latest_provider_lane_row = Some row
    }
  | Keeper_runtime_manifest.Pre_dispatch_blocked ->
    { scan with latest_pre_dispatch_blocked_row = Some row }
  | Keeper_runtime_manifest.Context_injected ->
    { scan with
      context_injected_count = scan.context_injected_count + 1
    ; latest_context_injected_row = Some row
    }
  | Keeper_runtime_manifest.Event_bus_correlated ->
    let decision = row.Keeper_runtime_manifest.decision in
    let scan =
      { scan with event_bus_count = scan.event_bus_count + 1 }
    in
    let scan =
      match Json_util.get_string decision "correlation_id" with
      | Some value ->
        { scan with
          event_bus_correlation_ids = value :: scan.event_bus_correlation_ids
        }
      | None -> scan
    in
    let scan =
      match Json_util.get_string decision "run_id" with
      | Some value ->
        { scan with event_bus_run_ids = value :: scan.event_bus_run_ids }
      | None -> scan
    in
    scan
  | Keeper_runtime_manifest_types.Turn_started -> { scan with start_row = Some row }
  | Keeper_runtime_manifest_types.Phase_gate_decided
  | Keeper_runtime_manifest_types.Runtime_routed
  | Keeper_runtime_manifest_types.Runtime_execution_built
  | Keeper_runtime_manifest_types.Runtime_completed | Keeper_runtime_manifest_types.Runtime_failed
  | Keeper_runtime_manifest_types.History_projection_observed
  | Keeper_runtime_manifest_types.Skill_preparation_observed | Keeper_runtime_manifest_types.Preparation_observed
  | Keeper_runtime_manifest_types.Checkpoint_loaded | Keeper_runtime_manifest_types.Checkpoint_saved
  | Keeper_runtime_manifest_types.Receipt_appended -> scan

let fold_window ~keeper_name ~trace_id ?turn_id ?on_match scan lines =
  List.fold_left
       (fun scan (line : Keeper_log_history.line) ->
          let scan = { scan with scanned_lines = scan.scanned_lines + 1 } in
          try
            let json = Yojson.Safe.from_string line.text in
            match Keeper_runtime_manifest.decode_persisted_row json with
            | Ok (Keeper_runtime_manifest.Active_row row)
              when manifest_row_matches ?turn_id keeper_name trace_id row ->
              Option.iter (fun f -> f line.before) on_match;
              update_runtime_manifest_scan scan row
            | Ok (Keeper_runtime_manifest.Unsupported_row (identity, unsupported))
              when trace_identity_matches ?turn_id keeper_name trace_id identity ->
              record_manifest_scan_diagnostic scan (Unsupported_event_row unsupported)
            | Ok (Keeper_runtime_manifest.Active_row _ | Keeper_runtime_manifest.Unsupported_row _) -> scan
            | Error detail ->
              record_manifest_scan_diagnostic scan (Invalid_manifest_row detail)
          with
          | Yojson.Json_error msg | Yojson.Safe.Util.Type_error (msg, _) ->
            record_manifest_scan_diagnostic scan (Invalid_json_row msg))
       scan lines

let selected_turn_scan ~keeper_name ~trace_id ~turn_id scan =
  let initial = make_runtime_manifest_scan ~path:scan.path ~limit:scan.limit
      ~scan_line_limit:scan.scan_line_limit ~scan_scope:scan.scan_scope in
  fold_window ~keeper_name ~trace_id ~turn_id { initial with window = scan.window } scan.unscoped_lines

let read_runtime_manifest_scan ~config ~keeper_name ~trace_id ?turn_id ?cursor ~limit () =
  let path = Keeper_runtime_manifest.path_for_trace config ~keeper_name ~trace_id in
  let scan_line_limit = runtime_manifest_tail_scan_line_limit ~limit in
  let scan = make_runtime_manifest_scan ~path ~limit ~scan_line_limit ~scan_scope:"tail" in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Keeper_log_history.read_page ~current_path:path ~trace_id ~turn_id ~limit
            ~max_lines:scan_line_limit ?cursor () with
    | Error error -> { scan with window = Error error }
    | Ok { lines; extent; older } ->
      (* The unscoped lens selects a turn after looking at the overview. Reuse
         these same captured bytes for that projection, including on old pages. *)
      let unscoped_lines = if Option.is_none turn_id then lines else [] in
      let visible = Queue.create () in
      let scan = fold_window ~keeper_name ~trace_id ?turn_id
          ~on_match:(push_bounded visible limit)
          { scan with window = Ok extent; unscoped_lines } lines in
      (* Evidence summaries describe the inspected physical window. The event
         pager resumes before the oldest displayed match, including when the
         display fills before the physical read budget. *)
      let older_cursor = if scan.total_rows > limit then Queue.peek_opt visible else older in
      { scan with older_cursor })
