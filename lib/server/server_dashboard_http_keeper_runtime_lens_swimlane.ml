(** Runtime-lens gap rendering and swimlane helpers.

    Split from {!Server_dashboard_http_keeper_api}; gap construction stays in
    the facade while repeated JSON rendering helpers live here. *)

open Server_dashboard_http_keeper_runtime_manifest_scan

type lane =
  | Lane_keeper
  | Lane_masc_policy_runtime
  | Lane_agent_core_agent
  | Lane_memory_context
  | Lane_tool_runtime

let lane_to_string = function
  | Lane_keeper -> "keeper"
  | Lane_masc_policy_runtime -> "masc_policy_runtime"
  | Lane_agent_core_agent -> "agent_core_agent"
  | Lane_memory_context -> "memory_context"
  | Lane_tool_runtime -> "tool_runtime"

type runtime_lens_gap =
  { code : string
  ; severity : string
  ; lane : lane
  ; detail : string option
  }

let runtime_lens_gap_json gap =
  `Assoc
    [
      ("code", `String gap.code);
      ("severity", `String gap.severity);
      ("lane", `String (lane_to_string gap.lane));
      ("detail", Json_encode.string_opt gap.detail);
    ]

let runtime_lens_gap_codes_for_lane gaps lane =
  gaps
  |> List.filter_map (fun gap ->
       if gap.lane = lane then Some gap.code else None)
  |> Json_util.dedupe_keep_order

let runtime_lens_event_count scan event =
  runtime_manifest_scan_event_count scan event

let runtime_lens_events_json scan events =
  events
  |> List.filter_map (fun event ->
       let count = runtime_lens_event_count scan event in
       if count = 0 then None
       else
         Some
           (`Assoc
             [
               ( "event",
                 `String (Keeper_runtime_manifest.event_kind_to_string event) );
               ("count", `Int count);
             ]))
  |> fun events -> `List events

let runtime_lens_keeper_terminal_status ~terminal_event_present scan =
  if terminal_event_present then "finished"
  else if
    runtime_lens_event_count scan Keeper_runtime_manifest.Pre_dispatch_blocked
    > 0
  then "blocked"
  else if scan.total_rows = 0 then "empty"
  else "open"

let runtime_lens_memory_terminal_status scan =
  if runtime_lens_event_count scan Keeper_runtime_manifest.Checkpoint_saved > 0
  then "checkpoint_saved"
  else if
    runtime_lens_event_count scan Keeper_runtime_manifest.Checkpoint_loaded > 0
  then "checkpoint_loaded"
  else if
    scan.context_injected_count > 0
    || scan.event_bus_count > 0
  then "context"
  else "empty"

(** F8 + P5: lane mandatory event sets, terminal policy, and completion proof.

    [finished] = the lane's terminal event is present.
                 This means "the turn reached a terminal state for this lane",
                 not "the lane fulfilled its contract".

    [complete] = all mandatory events for the lane are present AND
                 the terminal event is present (or the lane has no terminal).
                 This means "the lane fulfilled its proof policy".

    [mandatory_present] = all mandatory events are present but the lane
                          has not reached its terminal event.

    [incomplete] = some mandatory events are missing.

    Separation of "terminal" from "complete" is required because a turn can
    finish (Turn_finished) while a lane still lacks mandatory events
    (e.g., missing checkpoint save). *)

type lane_policy =
  { lane : lane
  ; mandatory_events : Keeper_runtime_manifest.event_kind list
  ; terminal_events : Keeper_runtime_manifest.event_kind list
  }

let lane_policies =
  [ { lane = Lane_keeper
    ; mandatory_events =
        [ Keeper_runtime_manifest.Turn_started
        ; Keeper_runtime_manifest.Turn_finished
        ]
    ; terminal_events = [ Keeper_runtime_manifest.Turn_finished ]
    }
    (* The dispatch is asserted here. Runtime_routed opens a candidate attempt
       and Runtime_completed / Runtime_failed closes it.

       The assertion is on presence, not on count: Runtime_routed is appended
       per candidate, so a turn carries 1-6 of them (median 2 over the live
       store) against a single closure. Of the 23,293 finished turns that hold
       a Runtime_routed row, 153 (0.66%) hold no Runtime_completed and no
       Runtime_failed — that is the condition this reports. Measured
       2026-09-04 over keepers/*/runtime-manifests under the base path,
       keyed the way
       read_runtime_manifest_scan scopes a turn (keeper_name, trace_id,
       keeper_turn_id). *)
  ; { lane = Lane_masc_policy_runtime
    ; mandatory_events = [ Keeper_runtime_manifest.Runtime_routed ]
    ; terminal_events =
        [ Keeper_runtime_manifest.Runtime_completed
        ; Keeper_runtime_manifest.Runtime_failed
        ]
    }
  ; { lane = Lane_agent_core_agent
    ; mandatory_events = [ Keeper_runtime_manifest.Checkpoint_saved ]
    ; terminal_events =
        [ Keeper_runtime_manifest.Checkpoint_saved ]
    }
  ; { lane = Lane_memory_context
    ; mandatory_events =
        [ Keeper_runtime_manifest.Context_injected
        ; Keeper_runtime_manifest.Checkpoint_loaded
        ; Keeper_runtime_manifest.Checkpoint_saved
        ]
    ; terminal_events = [ Keeper_runtime_manifest.Checkpoint_saved ]
    }
  ]

let event_lane = function
  | Keeper_runtime_manifest.Turn_started
  | Keeper_runtime_manifest.Phase_gate_decided
  | Keeper_runtime_manifest.Preparation_observed
  | Keeper_runtime_manifest.Pre_dispatch_blocked
  | Keeper_runtime_manifest.Receipt_appended
  | Keeper_runtime_manifest.Turn_finished -> Lane_keeper
  | Keeper_runtime_manifest.Runtime_routed
  | Keeper_runtime_manifest.Runtime_execution_built
  | Keeper_runtime_manifest.Runtime_completed
  | Keeper_runtime_manifest.Runtime_failed
  | Keeper_runtime_manifest.Provider_lane_resolved ->
    Lane_masc_policy_runtime
  | Keeper_runtime_manifest.History_projection_observed
  | Keeper_runtime_manifest.Checkpoint_loaded
  | Keeper_runtime_manifest.Checkpoint_saved ->
    Lane_agent_core_agent
  | Keeper_runtime_manifest.Context_injected
  | Keeper_runtime_manifest.Event_bus_correlated ->
    Lane_memory_context

let lane_policy_for_lane lane =
  List.find_opt (fun policy -> policy.lane = lane) lane_policies

(* Whether one lane event is owed by this turn.

   [Checkpoint_saved] is the AGENT_CORE checkpoint save. Its one producer,
   [Keeper_agent_run_finalize_response], saves on
   [Runtime_execution.Masc_agent_core] and refuses an AGENT_CORE checkpoint
   from [Official_client] (Codex app-server, Claude Code, Antigravity, ACP):
   that client keeps its own session. On an official-client turn the save is
   not missing. Nobody asked for it.

   An owner the projection cannot name keeps the event owed. Not knowing who
   ran the turn says nothing about whether the save was due. *)
type obligation =
  | Owed
  | Not_owed

let obligation ~checkpoint_owner (event : Keeper_runtime_manifest.event_kind) =
  let open Keeper_runtime_manifest in
  match event with
  | Checkpoint_saved ->
    (match checkpoint_owner with
     | Some Runtime_execution.Masc_agent_core -> Owed
     | Some Runtime_execution.Official_client -> Not_owed
     | None -> Owed)
  | Turn_started | Phase_gate_decided | Runtime_routed | Runtime_execution_built
  | Runtime_completed | Runtime_failed | Pre_dispatch_blocked
  | Provider_lane_resolved | Context_injected | History_projection_observed
  | Preparation_observed | Event_bus_correlated
  | Checkpoint_loaded | Receipt_appended | Turn_finished -> Owed

let owed_events ~checkpoint_owner events =
  List.filter
    (fun event ->
       match obligation ~checkpoint_owner event with
       | Owed -> true
       | Not_owed -> false)
    events

(* The runtime that answered the turn is on its turn_finished row:
   keeper_agent_run_receipt.ml writes the settled runtime id there. A turn
   still running, a row with no runtime id, and an id the catalog does not
   hold leave the owner unknown. An errored turn writes its routed id there,
   which can be a lane name; lane names are not catalog ids. *)
(* A scan over a trace window can hold several finished turns, and its event
   counts add them up. A turn's owner excuses an event only when every
   finished turn has that owner. A window of turns that ran on runtimes of
   different owners, or on one the lookup does not know, has no owner, so
   every event stays owed. *)
let finished_turns_checkpoint_owner ~checkpoint_owner_of_runtime_id scan =
  let owner_of runtime_id = Option.bind runtime_id checkpoint_owner_of_runtime_id in
  let agree owner other =
    match owner, other with
    | Some Runtime_execution.Masc_agent_core, Some Runtime_execution.Masc_agent_core
    | Some Runtime_execution.Official_client, Some Runtime_execution.Official_client ->
      owner
    | Some Runtime_execution.Masc_agent_core, Some Runtime_execution.Official_client
    | Some Runtime_execution.Official_client, Some Runtime_execution.Masc_agent_core
    | Some Runtime_execution.Masc_agent_core, None
    | Some Runtime_execution.Official_client, None
    | None, Some Runtime_execution.Masc_agent_core
    | None, Some Runtime_execution.Official_client
    | None, None -> None
  in
  match List.map owner_of scan.terminal_runtime_ids with
  | [] -> None
  | first :: rest -> List.fold_left agree first rest

type swimlane_completeness =
  | Completeness_complete
  | Completeness_finished
  | Completeness_mandatory_present
  | Completeness_incomplete
  | Completeness_not_observed
  | Completeness_not_applicable

let swimlane_completeness_to_string = function
  | Completeness_complete -> "complete"
  | Completeness_finished -> "finished"
  | Completeness_mandatory_present -> "mandatory_present"
  | Completeness_incomplete -> "incomplete"
  | Completeness_not_observed -> "not_observed"
  | Completeness_not_applicable -> "not_applicable"

let completeness_of_owed_events scan ~mandatory ~terminal =
  let present event = runtime_lens_event_count scan event > 0 in
  let mandatory_present = List.for_all present mandatory in
  let finished = List.exists present terminal in
  let terminal_required =
    match terminal with
    | [] -> false
    | _ :: _ -> true
  in
  let complete = mandatory_present && ((not terminal_required) || finished) in
  if complete then Completeness_complete
  else if finished then Completeness_finished
  else if mandatory_present then Completeness_mandatory_present
  else Completeness_incomplete

(* A lane whose declared events are all unowed by this turn has nothing to
   prove. That is its own verdict: neither complete (nothing was proven) nor
   incomplete (nothing is missing). A lane with no declared policy at all
   (tool_runtime today) is the same verdict: nothing was declared, so
   nothing can be proven present -- judging it complete would report a
   proof nobody made. *)
let runtime_lens_swimlane_completeness_typed ~checkpoint_owner scan lane =
  match lane_policy_for_lane lane with
  | None -> Completeness_not_applicable
  | Some policy ->
    let mandatory = owed_events ~checkpoint_owner policy.mandatory_events in
    let terminal = owed_events ~checkpoint_owner policy.terminal_events in
    (match policy.mandatory_events @ policy.terminal_events, mandatory @ terminal with
     | _ :: _, [] -> Completeness_not_applicable
     | [], _ | _ :: _, _ :: _ ->
       completeness_of_owed_events scan ~mandatory ~terminal)

let runtime_lens_swimlane_completeness ~checkpoint_owner scan lane =
  swimlane_completeness_to_string
    (runtime_lens_swimlane_completeness_typed ~checkpoint_owner scan lane)

let runtime_lens_swimlane_rendered_completeness ~checkpoint_owner scan lane
    ~gap_codes event_count =
  let completeness =
    match lane with
    | Lane_tool_runtime ->
      (* Only the selected turn's ledger can report tool coverage. *)
      if gap_codes <> [] then Completeness_incomplete
      else if event_count = 0 then Completeness_not_observed
      else Completeness_complete
    | Lane_keeper | Lane_masc_policy_runtime | Lane_agent_core_agent | Lane_memory_context ->
      runtime_lens_swimlane_completeness_typed ~checkpoint_owner scan lane
  in
  swimlane_completeness_to_string completeness

let runtime_lens_swimlane_json scan gaps ~checkpoint_owner ~lane ~label ~events
    ~terminal_status ~synthetic_events =
  let gap_codes = runtime_lens_gap_codes_for_lane gaps lane in
  let standard_event_count =
    events
    |> List.fold_left
         (fun total event -> total + runtime_lens_event_count scan event)
         0
  in
  let synthetic_event_count =
    List.fold_left (fun total (_, count) -> total + count) 0 synthetic_events
  in
  let event_count = standard_event_count + synthetic_event_count in
  let standard_events_json = runtime_lens_events_json scan events in
  let synthetic_events_json =
    List.map
      (fun (name, count) ->
         `Assoc [("event", `String name); ("count", `Int count)])
      synthetic_events
  in
  let all_events =
    match standard_events_json with
    | `List events -> `List (events @ synthetic_events_json)
    | other -> other
  in
  let dag_edges_json =
    List.map
      (fun (parent_event_id, event_id) ->
         `Assoc
           [
             ("parent_event_id", `String parent_event_id);
             ("event_id", `String event_id);
           ])
      scan.dag_edges
  in
  `Assoc
    [
      ("lane", `String (lane_to_string lane));
      ("label", `String label);
      ("event_count", `Int event_count);
      ("terminal_status", `String terminal_status);
      ( "completeness",
        `String
          (runtime_lens_swimlane_rendered_completeness ~checkpoint_owner scan
             lane ~gap_codes event_count) );
      ("gap_codes", Json_encode.string_list gap_codes);
      ( "gap_badge",
        match gap_codes with
        | code :: _ -> `String code
        | [] -> `Null );
      ("events", all_events);
      ("dag_edges", `List dag_edges_json);
    ]

let runtime_lens_agent_core_swimlane_json scan gaps ~checkpoint_owner =
  let open Keeper_runtime_manifest in
  let observed event = runtime_lens_event_count scan event > 0 in
  let terminal_status =
    if observed Checkpoint_saved then "checkpoint_saved"
    else if observed Checkpoint_loaded then "checkpoint_loaded"
    else if observed History_projection_observed then "projection_observed"
    else "empty"
  in
  runtime_lens_swimlane_json scan gaps ~checkpoint_owner ~lane:Lane_agent_core_agent
    ~label:"AGENT_CORE"
    ~events:[Checkpoint_loaded; Checkpoint_saved; History_projection_observed]
    ~terminal_status ~synthetic_events:[]
