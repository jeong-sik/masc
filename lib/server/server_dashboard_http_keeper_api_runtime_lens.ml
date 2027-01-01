open Server_dashboard_http_keeper_runtime_manifest_scan
open Server_dashboard_http_keeper_runtime_lens_swimlane

module Tools = Server_dashboard_http_keeper_runtime_lens_tools
module Scan_summary = Server_dashboard_http_keeper_api_scan_summary
module Reasoning_replay =
  Server_dashboard_http_keeper_runtime_lens_reasoning_replay

let selected_keeper_turn_id = Scan_summary.selected_keeper_turn_id
let terminal_event_present_for_turn = Scan_summary.terminal_event_present_for_turn

(* The owner of the runtime's resumable state, from its execution kind in the
   running catalog. The turn driver reads the same
   [Runtime_execution.checkpoint_owner] to decide whether to save. The
   catalog is the one running now, not the one at the turn: a runtime id
   whose execution kind changed since gives its new owner to old turns, and
   an id no longer in the catalog has no owner, which keeps every event
   owed. *)
let checkpoint_owner_of_runtime_id runtime_id =
  Option.map
    (fun (runtime : Runtime_instance.t) ->
       Runtime_execution.checkpoint_owner runtime.execution)
    (Runtime.get_runtime_by_id runtime_id)

let runtime_lens_json ~config ~keeper_name ~trace_id ?turn_id scan =
  let lane_decision =
    match scan.latest_provider_lane_decision with
    | Some decision -> decision
    | None -> `Assoc []
  in
  let keeper_turn_id = selected_keeper_turn_id ?turn_id scan in
  let terminal_event_present =
    terminal_event_present_for_turn ?keeper_turn_id scan
  in
  let swimlane_scan =
    match (turn_id, keeper_turn_id) with
    | Some _, _ | _, None -> scan
    | None, Some selected_turn_id ->
      selected_turn_scan ~keeper_name ~trace_id ~turn_id:selected_turn_id scan
  in
  let config_drift =
    Server_dashboard_http_keeper_runtime_lens_summaries.config_drift_summary_json
      ~config
      ~keeper_name
  in
  (* Each verdict reads the owner its own scan's finished turns share: the
     gaps read the trace window, the swimlanes the selected turn. A window
     whose turns have different owners has none. *)
  let gaps =
    Server_dashboard_http_keeper_runtime_lens_gaps.runtime_lens_gaps
      ~terminal_event_present
      ~config_drift
      ~checkpoint_owner:
        (finished_turns_checkpoint_owner ~checkpoint_owner_of_runtime_id scan)
      scan
  in
  let tools =
    Tools.read
      ~config ~keeper_name ~trace_id ~keeper_turn_id
  in
  let unfiltered_scan =
    match turn_id with
    | None -> Some scan
    | Some _ -> None
  in
  let reasoning_replay =
    Reasoning_replay.read
      ~config
      ~keeper_name
      ~trace_id
      ?turn_id
      ?selected_turn_id:keeper_turn_id
      ?full_scan:unfiltered_scan
      ~scan:swimlane_scan
      ()
  in
  let gaps = gaps @ tools.gaps in
  let checkpoint_owner =
    finished_turns_checkpoint_owner ~checkpoint_owner_of_runtime_id swimlane_scan
  in
  let has_provider_lane =
    runtime_manifest_scan_event_count scan
      Keeper_runtime_manifest.Provider_lane_resolved
    > 0
  in
  let provider_lane_status =
    Option.map
      (fun row -> row.Keeper_runtime_manifest.status)
      scan.latest_provider_lane_row
  in
  `Assoc
    [
      ( "turn_clock",
        `Assoc
          [
            ("trace_id", `String trace_id);
            ("keeper_turn_id", Json_encode.int_opt keeper_turn_id);
            ("max_agent_core_turn_count", Json_encode.int_opt scan.max_agent_core_turn_count);
            ("terminal_event_present", `Bool terminal_event_present);
            ( "terminal_event",
              if terminal_event_present then `String "turn_finished" else `Null );
          ] );
      ( "axes",
        `Assoc
          [
            ( "lifecycle",
              `Assoc
                [
                  ( "turn_started_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Turn_started) );
                  ( "phase_gate_decided_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Phase_gate_decided) );
                  ( "pre_dispatch_blocked_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Pre_dispatch_blocked) );
                  ( "receipt_appended_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Receipt_appended) );
                  ( "turn_finished_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Turn_finished) );
                  ( "terminal_status",
                    `String
                      (runtime_lens_keeper_terminal_status
                         ~terminal_event_present
                         scan) );
                ] );
            ( "provider_lane",
              `Assoc
                [
                  ("resolved", `Bool has_provider_lane);
                  ("status", Json_encode.string_opt provider_lane_status);
                  ( "resolved_lane",
                    Json_encode.string_opt
                      (Json_util.get_string lane_decision "resolved_lane")
                  );
                ] );
            ( "payload_role",
              `Assoc
                (Hashtbl.fold
                   (fun role count acc -> (role, `Int count) :: acc)
                   scan.payload_role_counts []) );
            ( "source_clock",
              `Assoc
                (Hashtbl.fold
                   (fun clock count acc -> (clock, `Int count) :: acc)
                   scan.source_clock_counts []) );
            ("config_drift", config_drift);
            ( "context",
              `Assoc
                [
                  ("context_injected_count", `Int scan.context_injected_count);
                  ( "event_bus_correlated_count",
                    `Int scan.event_bus_count );
                  ( "checkpoint_loaded_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Checkpoint_loaded) );
                  ( "checkpoint_saved_count",
                    `Int
                      (runtime_lens_event_count scan
                         Keeper_runtime_manifest.Checkpoint_saved) );
                ] );
          ] );
      ( "swimlanes",
        `Assoc
          [
            ( "keeper",
              runtime_lens_swimlane_json swimlane_scan gaps ~checkpoint_owner ~lane:Lane_keeper
                ~label:"Keeper"
                ~events:
                  [
                    Keeper_runtime_manifest.Turn_started;
                    Keeper_runtime_manifest.Phase_gate_decided;
                    Keeper_runtime_manifest.Preparation_observed;
                    Keeper_runtime_manifest.Pre_dispatch_blocked;
                    Keeper_runtime_manifest.Receipt_appended;
                    Keeper_runtime_manifest.Turn_finished;
                  ]
                ~terminal_status:
                  (runtime_lens_keeper_terminal_status ~terminal_event_present scan)
                ~synthetic_events:[]
            );
            ( "masc_policy_runtime",
              runtime_lens_swimlane_json swimlane_scan gaps ~checkpoint_owner
                ~lane:Lane_masc_policy_runtime ~label:"MASC Runtime"
                ~events:
                  [
                    Keeper_runtime_manifest.Runtime_routed;
                    Keeper_runtime_manifest.Provider_lane_resolved;
                  ]
                ~terminal_status:
                  (Option.value provider_lane_status
                     ~default:
                       (if has_provider_lane then "resolved" else "empty"))
                ~synthetic_events:[]
            );
            ( "agent_core_agent",
              runtime_lens_agent_core_swimlane_json swimlane_scan gaps
                ~checkpoint_owner );
            ( "tool_runtime",
              runtime_lens_swimlane_json swimlane_scan gaps ~checkpoint_owner ~lane:Lane_tool_runtime
                ~label:"Tool Runtime"
                ~events:[]
                ~synthetic_events:(match tools.edges with
                  | [] -> []
                  | calls -> [Tools.event, List.length calls])
                ~terminal_status:tools.status );
            ( "memory_context",
              runtime_lens_swimlane_json swimlane_scan gaps ~checkpoint_owner ~lane:Lane_memory_context
                ~label:"Memory/Context/Checkpoint"
                ~events:
                  [
                    Keeper_runtime_manifest.Context_injected;
                    Keeper_runtime_manifest.Event_bus_correlated;
                    Keeper_runtime_manifest.Checkpoint_loaded;
                    Keeper_runtime_manifest.Checkpoint_saved;
                  ]
                ~terminal_status:(runtime_lens_memory_terminal_status scan)
                ~synthetic_events:[] );
          ] );
      ("tool_coverage", tools.coverage);
      ( "clock_edges",
        `List (Server_dashboard_http_keeper_runtime_lens_clock_edges.clock_edge_jsons scan
               @ tools.edges) );
      ( "clock_groups",
        `List (Server_dashboard_http_keeper_runtime_lens_clock_groups.clock_group_jsons scan
               @ tools.groups) );
      ("gaps", `List (List.map runtime_lens_gap_json gaps));
      ("reasoning_replay", Reasoning_replay.to_json reasoning_replay);
    ]
