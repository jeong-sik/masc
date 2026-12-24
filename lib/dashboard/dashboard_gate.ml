(** Dashboard projection of the Keeper external-effect Gate.

    This module exposes only the non-hierarchical Gate mode, durable HITL
    queue, exact Always Allowed rules, and recent decisions. It derives no
    product policy or execution authority. *)

(* Which exact-output lane serves Gate Auto Judge, read from the published
   runtime registry. The first slot is the model that judges; later slots are
   AGENT_CORE failover order, followed by official-client fallback ids. These
   are configured route identities, not an inference or authentication receipt.
   An unpublished or busy registry reports itself as a
   closed unavailable variant instead of guessing (#26126). *)
let judge_lane_json () =
  let lane_id = Hitl_summary_worker.lane_id in
  let unavailable reason =
    `Assoc
      [ "status", `String "unavailable"
      ; "lane_id", `String lane_id
      ; "reason", `String reason
      ]
  in
  match Runtime_exact_output_registry.current () with
  | Error error ->
    unavailable (Runtime_exact_output_registry.publication_error_to_string error)
  | Ok registry ->
    (match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
     | Error error ->
       unavailable (Runtime_exact_output_registry.lane_resolution_error_to_string error)
     | Ok { slots } ->
       `Assoc
         [ "status", `String "available"
         ; "lane_id", `String lane_id
         ; ( "slots"
           , `List
               (List.map
                  (fun slot -> `String (Runtime_exact_output_registry.lane_slot_id slot))
                  slots) )
         ])
;;

type scope =
  | Workspace of { decides : string -> bool }
  | Selected of
      { keepers : string list
      ; decides : (string -> bool) option
      ; principal : (string -> string option) option
      }

let hitl_status_json ~base_path ~scope =
  let mode json =
    match scope with
    | Workspace _ -> json
    | Selected _ ->
      let fields = Yojson.Safe.Util.to_assoc json in
      `Assoc
        (List.filter_map
           (function
             | (("mode" | "configured" | "state"), _) as field -> Some field
             | "read_error", _ -> Some ("read_error", `String "Gate mode unavailable")
             | _ -> None)
           fields)
  in
  let judge_lane =
    match scope with
    | Workspace _ -> judge_lane_json ()
    | Selected _ ->
      `Assoc
        [ "status", `String "unavailable"
        ; "lane_id", `String Hitl_summary_worker.lane_id
        ; "reason", `String "Judge configuration is not part of this timeline."
        ]
  in
  `Assoc
    [ "gate_mode", mode (Keeper_gate_mode.status_json ~base_path)
    ; (* Calls that leave for an attached outside service ride their own
         lane; opening the workspace lane does not open this one. *)
      "external_gate_mode", mode (Keeper_gate_mode.status_json_external ~base_path)
    ; "judge_lane", judge_lane
    ]
;;

(* The page bounds travel with the rows. Without them a client cannot tell an
   empty window from a store it never reached, or a complete history from the
   newest slice of one. *)
let recent_resolved_page_json (history : Keeper_approval.Audit.resolved_history) =
  `Assoc
    [ "returned", `Int (List.length history.resolved_rows)
    ; "matched", `Int history.resolved_matched
    ; "limit", `Int history.resolved_limit
    ; "window_minutes", `Int history.resolved_window_minutes
    ; "truncated", `Bool (history.resolved_matched > history.resolved_limit)
    ; "scan_exhausted", `Bool history.resolved_scan_exhausted
    ]
;;

module Names = Set.Make (String)

(* The producer owns the identity envelope. Never guess a service from an
   argument, from the approval summary, or from an opaque Gate operation. *)
let pending_identity (entry : Keeper_approval_queue_rules_types.pending_approval) =
  if not (String.equal entry.tool_name Keeper_identity_gate.gate_operation) then None
  else
    match Keeper_identity_gate.replay_of_gate_input entry.input with
    | Error _ -> None
    | Ok call ->
      External_activity.gate_identity ~keeper:entry.keeper_name ~approval_id:entry.id
        ~provider_id:call.provider_id ~remote_name:call.remote_name
;;

let queue_items ~base_path ~scope =
  match scope with
  | Workspace { decides } ->
    Keeper_approval_queue.list_pending_decider_json_for_workspace ~decides ~base_path
    |> Result.map (fun rows -> rows, [])
  | Selected { keepers = []; _ } -> Ok ([], [])
  | Selected { keepers; decides; principal } ->
    let names = Names.of_list keepers in
    let unavailable : Keeper_approval_queue_result.storage_error =
      { path = "approval queue"; reason = "unavailable" }
    in
    (match Keeper_approval_queue.pending_entries_snapshot_for_workspace ~base_path with
     | Error _ | Ok { read_errors = _ :: _; _ } -> Error unavailable
     | Ok { entries; read_errors = []; _ } ->
       let visible =
         List.filter (fun (entry : Keeper_approval_queue_rules_types.pending_approval) ->
           Names.mem entry.keeper_name names) entries
       in
       let input =
         match decides with
         | Some decides -> Keeper_approval_queue_projection.Masked_and_original_input { decides }
         | None -> Keeper_approval_queue_projection.No_input
       in
       let rows = List.map (fun entry ->
         `Assoc (Keeper_approval_queue_projection.pending_entry_json_fields ~input entry))
           visible
       in
       let identities = match principal with
         | None -> []
         | Some _ -> List.filter_map pending_identity visible
       in
       Ok (rows, identities))
;;

let resolved_identities ~base_path ~principal rows =
  let ( let* ) = Option.bind in
  let request json =
    let* tool = Safe_ops.json_string_opt "tool_name" json in
    if not (String.equal tool Keeper_identity_gate.gate_operation) then None
    else (
      let* name = Safe_ops.json_string_opt "keeper_name" json in
      let* id = Safe_ops.json_string_opt "id" json in
      let* principal = principal name in
      Some (External_activity.Keeper { name; principal }, id))
  in
  External_activity.gate_identities ~base_path (List.filter_map request rows)
;;

let rules_json ~base_path ~scope =
  let unavailable error =
    `List [], `Assoc [ "state", `String "unavailable"; "error", `String error ]
  in
  match scope with
  | Selected _ -> unavailable "Workspace rules are not part of this timeline."
  | Workspace _ ->
    (match Keeper_approval_queue_rules.list_rules_dashboard_json ~base_path () with
     | Ok json -> json, `Assoc [ "state", `String "ready" ]
     | Error error ->
       unavailable (Keeper_approval_queue_rules_types.rule_store_error_to_string error))
;;

let gate_json ~scope ~base_path ~limit ~window_minutes =
  let approval_queue, approval_queue_state, pending =
    match queue_items ~base_path ~scope with
    | Ok (items, pending) ->
      `List items, Keeper_approval_queue_result.approval_queue_ready_state_json, pending
    | Error error ->
      `Null, Keeper_approval_queue_result.approval_queue_unavailable_state_json error, []
  in
  (* NDT-OK: HTTP observation boundary; captured once for the pure projection,
     matching [Keeper_gate_tool_events.read]. *)
  let now_ts = Unix.gettimeofday () in
  let recent =
    match scope with
    | Workspace _ ->
      Keeper_approval.Audit.list_recent_resolved ~base_path ~now_ts ~limit ~window_minutes ()
    | Selected { keepers; _ } ->
      Keeper_approval.Audit.list_recent_resolved_for_keepers
        ~base_path ~now_ts ~keepers ~limit ~window_minutes
  in
  let recent_resolved, recent_resolved_page, recent_resolved_state =
    match recent with
    | Ok history ->
      ( `List history.resolved_rows
      , recent_resolved_page_json history
      , `Assoc [ "state", `String "ready" ] )
    | Error error ->
      let detail =
        match scope with
        | Workspace _ -> error.detail
        | Selected _ -> "Gate history unavailable"
      in
      ( `Null
      , `Null
      , `Assoc
          [ "state", `String "unavailable"
          ; "stage", `String (Keeper_approval.Audit.read_stage_to_string error.stage)
          ; "error", `String detail
          ] )
  in
  let approval_rules, approval_rules_state = rules_json ~base_path ~scope in
  let operations =
    match scope with
    | Workspace _ | Selected { principal = None; _ } -> []
    | Selected { principal = Some principal; _ } ->
      let recorded = match recent with
        | Ok history -> resolved_identities ~base_path ~principal history.resolved_rows
        | Error _ -> []
      in
      [ "identity_operations", `List (pending @ recorded) ]
  in
  `Assoc
    (operations @ [ "generated_at", `String (Masc_domain.now_iso ())
    ; ( "note"
      , `String
          "External effects use exact Always Allowed, Auto Judge, or nonblocking human HITL." )
    ; "approval_queue", approval_queue
    ; "approval_queue_state", approval_queue_state
    ; "recent_resolved", recent_resolved
    ; "recent_resolved_page", recent_resolved_page
    ; "recent_resolved_state", recent_resolved_state
    ; "approval_rules", approval_rules
    ; "approval_rules_state", approval_rules_state
    ; "hitl", hitl_status_json ~base_path ~scope
    ])
;;

let dashboard_json ~decides = gate_json ~scope:(Workspace { decides })

let scoped_json ~base_path ~keepers ~decides ~principal ~limit ~window_minutes =
  gate_json ~scope:(Selected { keepers; decides; principal }) ~base_path ~limit ~window_minutes
;;
