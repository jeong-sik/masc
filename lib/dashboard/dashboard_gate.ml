(** The connector timeline's view of the Keeper external-effect Gate: the
    durable HITL queue and recent decisions of the Keepers its reader may read.
    It derives no product policy or execution authority. *)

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

let queue_items ~base_path ~keepers ~decision_route =
  match keepers with
  | [] -> `List [], []
  | _ :: _ ->
    let names = Names.of_list keepers in
    (match Keeper_approval_queue.pending_entries_snapshot_for_workspace ~base_path with
     | Error _ | Ok { read_errors = _ :: _; _ } -> `Null, []
     | Ok { entries; read_errors = []; _ } ->
       let visible =
         List.filter (fun (entry : Keeper_approval_queue_rules_types.pending_approval) ->
           Names.mem entry.keeper_name names) entries
       in
       let waits_for_person = Keeper_gate_person.waits_for_person ~base_path in
       let rows = List.map (fun entry ->
         let access = decision_route entry in
         let input = Keeper_approval_queue_projection.Masked_and_original_input
             { decides = Fun.const (Keeper_approval_reviewer.may_read_original access) }
         in
         `Assoc (("waits_for_person", `Bool (waits_for_person entry)) ::
                 ("decision_route", Json_encode.string_opt
                   (Option.map Keeper_approval_reviewer.route_name access)) ::
                 Keeper_approval_queue_projection.pending_entry_json_fields ~input entry))
           visible
       in
       `List rows, List.filter_map pending_identity visible)
;;

let resolved_identities ~base_path ~principal rows =
  let open Option.Syntax in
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

let scoped_json ~scope ~base_path ~keepers ~decision_route ~principal ~limit ~window_minutes =
  let approval_queue, pending = queue_items ~base_path ~keepers ~decision_route in
  (* NDT-OK: HTTP observation boundary; captured once for the pure projection,
     matching [Keeper_gate_tool_events.read]. *)
  let now_ts = Unix.gettimeofday () in
  let recent_resolved, recent_resolved_page, recorded =
    match
      Keeper_approval.Audit.list_recent_resolved_for_keepers
        ~scope ~base_path ~now_ts ~keepers ~limit ~window_minutes
    with
    | Ok history ->
      ( `List history.resolved_rows
      , recent_resolved_page_json history
      , resolved_identities ~base_path ~principal history.resolved_rows )
    | Error _ -> `Null, `Null, []
  in
  `Assoc
    [ "resolution_scope", `String (match scope with All_resolutions -> "all" | Rejections -> "reject")
    ; "identity_operations", `List (pending @ recorded)
    ; "approval_queue", approval_queue
    ; "recent_resolved", recent_resolved
    ; "recent_resolved_page", recent_resolved_page
    ]
;;
