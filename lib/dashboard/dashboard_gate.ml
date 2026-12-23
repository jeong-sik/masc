(** The connector timeline's view of the Keeper external-effect Gate: the
    durable HITL queue and recent decisions of the Keepers its reader may read,
    and the Gate modes. It derives no product policy or execution authority. *)

(* The timeline shows neither the judge's configuration nor the workspace
   rules, and says so where the shared Gate decoder looks for them. *)
let hitl_status_json ~base_path =
  let mode json =
    `Assoc
      (List.filter_map
         (function
           | (("mode" | "configured" | "state"), _) as field -> Some field
           | "read_error", _ -> Some ("read_error", `String "Gate mode unavailable")
           | _ -> None)
         (Yojson.Safe.Util.to_assoc json))
  in
  `Assoc
    [ "gate_mode", mode (Keeper_gate_mode.status_json ~base_path)
    ; (* Calls that leave for an attached outside service ride their own
         lane; opening the workspace lane does not open this one. *)
      "external_gate_mode", mode (Keeper_gate_mode.status_json_external ~base_path)
    ; ( "judge_lane"
      , `Assoc
          [ "status", `String "unavailable"
          ; "lane_id", `String Hitl_summary_worker.lane_id
          ; "reason", `String "Judge configuration is not part of this timeline."
          ] )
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

let queue_items ~base_path ~keepers ~decides =
  match keepers with
  | [] -> Ok ([], [])
  | _ :: _ ->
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
       Ok (rows, List.filter_map pending_identity visible))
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

let scoped_json ~base_path ~keepers ~decides ~principal ~limit ~window_minutes =
  let approval_queue, approval_queue_state, pending =
    match queue_items ~base_path ~keepers ~decides with
    | Ok (items, pending) ->
      `List items, Keeper_approval_queue_result.approval_queue_ready_state_json, pending
    | Error error ->
      `Null, Keeper_approval_queue_result.approval_queue_unavailable_state_json error, []
  in
  (* NDT-OK: HTTP observation boundary; captured once for the pure projection,
     matching [Keeper_gate_tool_events.read]. *)
  let now_ts = Unix.gettimeofday () in
  let recent_resolved, recent_resolved_page, recent_resolved_state, recorded =
    match
      Keeper_approval.Audit.list_recent_resolved_for_keepers
        ~base_path ~now_ts ~keepers ~limit ~window_minutes
    with
    | Ok history ->
      ( `List history.resolved_rows
      , recent_resolved_page_json history
      , `Assoc [ "state", `String "ready" ]
      , resolved_identities ~base_path ~principal history.resolved_rows )
    | Error error ->
      ( `Null
      , `Null
      , `Assoc
          [ "state", `String "unavailable"
          ; "stage", `String (Keeper_approval.Audit.read_stage_to_string error.stage)
          ; "error", `String "Gate history unavailable"
          ]
      , [] )
  in
  `Assoc
    [ "identity_operations", `List (pending @ recorded)
    ; "generated_at", `String (Masc_domain.now_iso ())
    ; ( "note"
      , `String
          "External effects use exact Always Allowed, Auto Judge, or nonblocking human HITL." )
    ; "approval_queue", approval_queue
    ; "approval_queue_state", approval_queue_state
    ; "recent_resolved", recent_resolved
    ; "recent_resolved_page", recent_resolved_page
    ; "recent_resolved_state", recent_resolved_state
    ; "approval_rules", `List []
    ; ( "approval_rules_state"
      , `Assoc
          [ "state", `String "unavailable"
          ; "error", `String "Workspace rules are not part of this timeline."
          ] )
    ; "hitl", hitl_status_json ~base_path
    ]
;;
