module FC = Patchbay_first_class

type verdict =
  | Verdict_approved
  | Verdict_rejected

let verdict_to_string = function
  | Verdict_approved -> "approved"
  | Verdict_rejected -> "rejected"

let verdict_of_string = function
  | "approved" -> Some Verdict_approved
  | "rejected" -> Some Verdict_rejected
  | _ -> None

let equal_verdict a b =
  match (a, b) with
  | Verdict_approved, Verdict_approved -> true
  | Verdict_rejected, Verdict_rejected -> true
  | Verdict_approved, Verdict_rejected -> false
  | Verdict_rejected, Verdict_approved -> false

type task_transition =
  | Task_claimed
  | Task_started
  | Task_done
  | Task_cancelled
  | Task_released

let task_transition_to_string = function
  | Task_claimed -> "claimed"
  | Task_started -> "in_progress"
  | Task_done -> "done"
  | Task_cancelled -> "cancelled"
  | Task_released -> "todo"

let all_task_transitions =
  [ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]

let task_transition_of_string raw =
  List.find_opt
    (fun transition -> String.equal (task_transition_to_string transition) raw)
    all_task_transitions

type goal_phase =
  | Goal_executing
  | Goal_verifying
  | Goal_awaiting_confirmation
  | Goal_completed
  | Goal_dropped
  | Goal_paused
  | Goal_blocked
[@@deriving enumerate]

let goal_phase_to_string = function
  | Goal_executing -> "executing"
  | Goal_verifying -> "verifying"
  | Goal_awaiting_confirmation -> "awaiting_confirmation"
  | Goal_completed -> "completed"
  | Goal_dropped -> "dropped"
  | Goal_paused -> "paused"
  | Goal_blocked -> "blocked"

let goal_phase_of_string raw =
  List.find_opt
    (fun phase -> String.equal (goal_phase_to_string phase) raw)
    all_of_goal_phase

let equal_goal_phase a b =
  String.equal (goal_phase_to_string a) (goal_phase_to_string b)

type fusion_result = Fusion_settled | Fusion_degraded

type trigger_fact =
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Task_submitted
  | Task_created
  | Task_transitioned of task_transition
  | Goal_phase_changed of goal_phase
  | Goal_criterion_reviewed
  | Verification_verdict of {
      verdict : verdict;
      producer : string option;
    }
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Fusion_finished of { result : fusion_result; subject : Patchbay_first_class.payload_ref option }
  | Schedule_tick of { keeper_name : string; message : string }
  | Group_all_idle
  | Patch_stalled of Patchbay_first_class.payload_ref option
  | Barrier_released of Patchbay_first_class.payload_ref option

let schedule_tick_of_fact = function
  | Schedule_tick { keeper_name; message } -> Some (keeper_name, message)
  | Tool_called _
  | Tool_succeeded _
  | Tool_failed _
  | Turn_closed
  | Task_submitted
  | Task_created
  | Task_transitioned _
  | Goal_phase_changed _
  | Goal_criterion_reviewed
  | Verification_verdict _
  | Addon_output_committed _
  | Addon_action_completed _
  | Fusion_finished _
  | Group_all_idle
  | Patch_stalled _
  | Barrier_released _ ->
      None

let trigger_fact_to_string = function
  | Tool_called { tool_name } -> "tool_called:" ^ tool_name
  | Tool_succeeded { tool_name } -> "tool_succeeded:" ^ tool_name
  | Tool_failed { tool_name } -> "tool_failed:" ^ tool_name
  | Turn_closed -> "turn_closed"
  | Task_submitted -> "task_submitted"
  | Task_created -> "task_created"
  | Task_transitioned transition ->
      "task_transitioned:" ^ task_transition_to_string transition
  | Goal_phase_changed phase ->
      "goal_phase_changed:" ^ goal_phase_to_string phase
  | Goal_criterion_reviewed -> "goal_criterion_reviewed"
  | Verification_verdict { verdict; producer = _ } ->
      "verification_verdict:" ^ verdict_to_string verdict
  | Addon_output_committed { output_id } ->
      "addon_output_committed:" ^ output_id
  | Addon_action_completed { action_id } ->
      "addon_action_completed:" ^ action_id
  | Fusion_finished {result=Fusion_settled;_} -> "fusion_settled"
  | Fusion_finished {result=Fusion_degraded;_} -> "fusion_degraded"
  | Schedule_tick _ -> "schedule_tick"
  | Group_all_idle -> "group_all_idle"
  | Patch_stalled _ -> "patch_stalled"
  | Barrier_released _ -> "barrier_released"

let trigger_fact_of_string raw =
  let head, name =
    match String.index_opt raw ':' with
    | None -> (raw, None)
    | Some at ->
        ( String.sub raw 0 at,
          Some (String.sub raw (at + 1) (String.length raw - at - 1)) )
  in
  match (head, name) with
  | "tool_called", Some tool_name -> Some (Tool_called { tool_name })
  | "tool_succeeded", Some tool_name -> Some (Tool_succeeded { tool_name })
  | "tool_failed", Some tool_name -> Some (Tool_failed { tool_name })
  | "turn_closed", None -> Some Turn_closed
  | "task_submitted", None -> Some Task_submitted
  | "task_created", None -> Some Task_created
  | "task_transitioned", Some transition ->
      Option.map
        (fun transition -> Task_transitioned transition)
        (task_transition_of_string transition)
  | "goal_phase_changed", Some phase ->
      Option.map
        (fun phase -> Goal_phase_changed phase)
        (goal_phase_of_string phase)
  | "goal_criterion_reviewed", None -> Some Goal_criterion_reviewed
  | "verification_verdict", Some verdict ->
      Option.map
        (fun verdict -> Verification_verdict { verdict; producer = None })
        (verdict_of_string verdict)
  | "addon_output_committed", Some output_id ->
      Some (Addon_output_committed { output_id })
  | "addon_action_completed", Some action_id ->
      Some (Addon_action_completed { action_id })
  | "fusion_settled", None -> Some (Fusion_finished {result=Fusion_settled;subject=None})
  | "fusion_degraded", None -> Some (Fusion_finished {result=Fusion_degraded;subject=None})
  | "schedule_tick", None ->
      Some (Schedule_tick { keeper_name = ""; message = "" })
  | "group_all_idle", None -> Some Group_all_idle
  | "patch_stalled", None -> Some (Patch_stalled None)
  | "barrier_released", None -> Some (Barrier_released None)
  | _, (None | Some _) -> None

type visit_recipient = Patchbay_task_input.visit_recipient = Keeper_visit of string | Stall_visit of string
type cable_visit = Patchbay_task_input.cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient }
type causal_root = Patchbay_task_input.causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list }

type trigger_envelope = {
  event_id : string;
  source : FC.module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : FC.payload_ref list;
  actor : string option;
  causes : causal_root list;
}

let is_webhook_event_id value =
  let prefix = "webhook:" in
  if not (String.starts_with ~prefix value) then false else
  let hex = String.sub value (String.length prefix) (String.length value - String.length prefix) in
  match Agent_core_sha256.consistent_of_hex_opt hex with
  | Some digest -> String.equal (Agent_core_sha256.to_hex digest) hex
  | None -> false

let is_addon_action_terminal (event : trigger_envelope) =
  match event.fact with
  | Addon_action_completed _ ->
      (match event.source with
       | FC.Mod_addon _ -> true
       | Mod_keeper _ | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier
       | Mod_board _ | Mod_schedule _ | Mod_fusion _ | Mod_tool _ | Mod_utility _ -> false)
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed
  | Task_submitted | Task_created | Task_transitioned _ | Goal_phase_changed _
  | Goal_criterion_reviewed | Verification_verdict _ | Addon_output_committed _
  | Fusion_finished _ | Schedule_tick _ | Group_all_idle | Patch_stalled _ | Barrier_released _ -> false

let is_fusion_terminal (event : trigger_envelope) =
  match event.fact with
  | Fusion_finished _ ->
      (match event.source with
       | FC.Mod_fusion _ -> true
       | Mod_keeper _ | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier
       | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _ -> false)
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed
  | Task_submitted | Task_created | Task_transitioned _ | Goal_phase_changed _
  | Goal_criterion_reviewed | Verification_verdict _ | Addon_output_committed _
  | Addon_action_completed _ | Schedule_tick _ | Group_all_idle | Patch_stalled _ | Barrier_released _ -> false

let is_native_terminal event = is_fusion_terminal event || is_addon_action_terminal event

type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : goal_phase }
  | Gate_group_has_idle of FC.slug
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

type insert_point =
  | Before_turn
  | Before_tool of { tool_filter : string option }
  | After_tool of { tool_filter : string option }
  | Before_transition

type insert_decision =
  | Insert_continue
  | Insert_inject_context of FC.payload_ref list
  | Insert_refuse of { reason : string }
  | Insert_require_approval of { reason : string }

type cable_filter =
  | Filter_any
  | Filter_verdict of verdict
  | Filter_tool_name of string
  | Filter_goal_id of string
  | Filter_has_ref of FC.payload_ref_kind

type cable = {
  id : string;
  from_jack : FC.out_jack;
  to_jack : FC.in_jack;
  wake : FC.wake_mode;
  filter : cable_filter;
  exclude_actor : bool;
  gate : gate_condition option;
}

type addon_tool_ref = {
  run_id : string;
  installation_id : string;
  tool_name : string;
}

type insert_scope =
  [ `All_keepers
  | `Group of FC.slug
  | `Keeper of string
  ]

type insert_binding = {
  id : string;
  target_scope : insert_scope;
  point : insert_point;
  handler_addon : addon_tool_ref option;
  gate : gate_condition option;
}

type fusion_seat_role =
  | Fusion_input | Fusion_panel of string | Fusion_first_judge of string
  | Fusion_final_judge | Fusion_output

type fusion_seat = {
  preset : Patchbay_first_class.slug;
  node : Fusion_seat_graph.node;
  role : fusion_seat_role;
}

let fusion_seat ~preset node =
  let open Fusion_seat_graph in
  let make role = Ok {preset; node; role} in
  match node with
  | Input -> make Fusion_input
  | Output -> make Fusion_output
  | Seat (Panel_seat id | Judge_seat (First id)) when String.trim id = "" ->
      Error "named Fusion seats require a non-blank member"
  | Seat (Panel_seat id) -> make (Fusion_panel id)
  | Seat (Judge_seat (First id)) -> make (Fusion_first_judge id)
  | Seat (Judge_seat Single) -> make Fusion_final_judge
  | Seat (Judge_seat (Refine_pass | Meta | Stage_meta _ | Final_meta)) ->
      Error ("not an editable Fusion preset seat: " ^ node_to_string node)

let fusion_seat_fields = function
  | Fusion_input -> ("fusion_input", None)
  | Fusion_panel id -> ("fusion_panel", Some id)
  | Fusion_first_judge id -> ("fusion_judge", Some id)
  | Fusion_final_judge -> ("fusion_final", None)
  | Fusion_output -> ("fusion_output", None)

type utility_spec =
  [ `Join of string list
  | `Fusion_seat of fusion_seat
  | `Gate of gate_condition
  | `Switch of (string * cable_filter) list
  ]

let utility_kind_of_spec : utility_spec -> FC.utility_kind = function
  | `Join slots -> FC.Util_join slots
  | `Fusion_seat _ -> FC.Util_fusion_seat
  | `Gate _ -> FC.Util_gate
  | `Switch branches -> FC.Util_switch (List.map fst branches)

let utility_out_ports : utility_spec -> FC.out_port list = function
  | `Fusion_seat {role=Fusion_output; _} -> []
  | `Fusion_seat {role=(Fusion_input | Fusion_panel _ | Fusion_first_judge _ | Fusion_final_judge); _}
  | `Join (_ : string list) | `Gate (_ : gate_condition) -> [ FC.Out_utility_fire ]
  | `Switch branches ->
      List.map (fun (branch, (_ : cable_filter)) -> FC.Out_switch_branch branch)
        branches

let out_port_of_goal_phase = function
  | Goal_executing -> FC.Out_goal_executing
  | Goal_verifying -> FC.Out_goal_verifying
  | Goal_awaiting_confirmation -> FC.Out_goal_awaiting_confirmation
  | Goal_completed -> FC.Out_goal_completed
  | Goal_dropped -> FC.Out_goal_dropped
  | Goal_paused -> FC.Out_goal_paused
  | Goal_blocked -> FC.Out_goal_blocked

let out_ports_of_fact = function
  | Tool_called _ -> [ FC.Out_tool_called ]
  | Tool_succeeded _ -> [ FC.Out_tool_succeeded ]
  | Tool_failed _ -> [ FC.Out_tool_failed ]
  | Turn_closed -> [ FC.Out_turn_closed ]
  | Task_submitted -> [ FC.Out_task_submitted ]
  | Task_created -> [ FC.Out_task_created ]
  | Task_transitioned Task_claimed -> [ FC.Out_task_claimed ]
  | Task_transitioned Task_started -> [ FC.Out_task_started ]
  | Task_transitioned Task_done -> [ FC.Out_task_done ]
  | Task_transitioned Task_cancelled -> [ FC.Out_task_cancelled ]
  | Task_transitioned Task_released -> []
  | Goal_phase_changed phase -> [ FC.Out_goal_phase_changed; out_port_of_goal_phase phase ]
  | Goal_criterion_reviewed -> [ FC.Out_goal_criterion_reviewed ]
  | Verification_verdict { verdict = Verdict_approved; producer = _ } ->
      [ FC.Out_verdict_approved ]
  | Verification_verdict { verdict = Verdict_rejected; producer = _ } ->
      [ FC.Out_verdict_rejected ]
  | Addon_output_committed { output_id } -> [ FC.Out_addon_output output_id ]
  | Addon_action_completed { action_id } ->
      [ FC.Out_addon_action_completed action_id ]
  | Fusion_finished {result=Fusion_settled;_} -> [FC.Out_fusion_settled]
  | Fusion_finished {result=Fusion_degraded;_} -> [FC.Out_fusion_degraded]
  | Schedule_tick _ -> [ FC.Out_schedule_tick ]
  | Group_all_idle -> [ FC.Out_group_all_idle ]
  | Patch_stalled _ -> [ FC.Out_stalled ]
  | Barrier_released _ -> [ FC.Out_utility_fire ]

let is_patch_stalled = function
  | Patch_stalled _ -> true
  | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Turn_closed | Task_submitted | Task_created | Task_transitioned _
  | Goal_phase_changed _ | Goal_criterion_reviewed
  | Verification_verdict _ | Addon_output_committed _
  | Addon_action_completed _ | Fusion_finished _ | Schedule_tick _ | Group_all_idle | Barrier_released _ ->
      false

let out_port_matches_fact port fact =
  if FC.equal_out_port port FC.Out_all then
    not (is_patch_stalled fact)
  else
    List.exists (FC.equal_out_port port) (out_ports_of_fact fact)

let dedup_addrs addrs =
  let rec loop acc = function
    | [] -> List.rev acc
    | addr :: rest ->
        if List.exists (FC.equal_module_addr addr) acc then
          loop acc rest
        else
          loop (addr :: acc) rest
  in
  loop [] addrs

let keeper_and_group_addrs ~groups_of_keeper raw_keeper =
  match FC.parse_module_addr ("keeper:" ^ String.trim raw_keeper) with
  | Ok (FC.Mod_keeper keeper_name as keeper_addr) ->
      keeper_addr
      :: List.map (fun gid -> FC.Mod_group gid) (groups_of_keeper keeper_name)
  | Ok
      ( FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
      | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
 | FC.Mod_addon _ | FC.Mod_tool _
 | FC.Mod_utility _ )
  | Error _ ->
      []

let heard_source_kind = function
  | FC.Mod_goal (FC.Specific_goal _) ->
      Patchbay_heard_at_laws.SK_Goal_specific
  | FC.Mod_goal FC.All_goals -> Patchbay_heard_at_laws.SK_Goal_all
  | FC.Mod_board (FC.Sub_board _) -> Patchbay_heard_at_laws.SK_Board_sub
  | FC.Mod_board FC.All_boards -> Patchbay_heard_at_laws.SK_Board_all
  | FC.Mod_tasks -> Patchbay_heard_at_laws.SK_Tasks
  | FC.Mod_verifier -> Patchbay_heard_at_laws.SK_Verifier
  | FC.Mod_keeper _ -> Patchbay_heard_at_laws.SK_Keeper
  | FC.Mod_group _ | FC.Mod_fusion _ | FC.Mod_schedule _
  | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_utility _ -> Patchbay_heard_at_laws.SK_Other
;;

let heard_fact_class = function
  | Task_submitted -> Patchbay_heard_at_laws.FK_Task_submitted
  | Task_created -> Patchbay_heard_at_laws.FK_Task_created
  | Verification_verdict _ ->
      Patchbay_heard_at_laws.FK_Verification_verdict
  | Turn_closed -> Patchbay_heard_at_laws.FK_Turn_closed
  | Patch_stalled _ -> Patchbay_heard_at_laws.FK_Patch_stalled
  | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Task_transitioned _ | Goal_phase_changed _ | Goal_criterion_reviewed | Addon_output_committed _ | Addon_action_completed _
  | Fusion_finished _ | Schedule_tick _ | Group_all_idle | Barrier_released _ -> Patchbay_heard_at_laws.FK_Other
;;

let heard_keeper_ref (env : trigger_envelope) =
  match env.source with
  | FC.Mod_tasks -> env.actor
  | FC.Mod_verifier -> (
      match env.fact with
      | Verification_verdict { producer; _ } -> producer
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_created | Task_transitioned _
      | Goal_phase_changed _ | Goal_criterion_reviewed
      | Addon_output_committed _ | Addon_action_completed _ | Fusion_finished _
      | Schedule_tick _ | Group_all_idle | Patch_stalled _ | Barrier_released _ -> None)
  | FC.Mod_goal _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_keeper _ | FC.Mod_group _
  | FC.Mod_fusion _
  | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_utility _ -> None
;;

let heard_has_keeper (env : trigger_envelope) =
  Option.is_some (heard_keeper_ref env)
;;

let heard_at ~groups_of_keeper (env : trigger_envelope) =
  (match
     Patchbay_heard_at_laws.heard_decide
       (heard_source_kind env.source)
       (heard_fact_class env.fact)
       (heard_has_keeper env)
   with
  | Patchbay_heard_at_laws.HS_Source_only -> [ env.source ]
  | Patchbay_heard_at_laws.HS_Source_and_goal_wildcard ->
      dedup_addrs [ env.source; FC.Mod_goal FC.All_goals ]
  | Patchbay_heard_at_laws.HS_Source_and_board_wildcard ->
      dedup_addrs [ env.source; FC.Mod_board FC.All_boards ]
  | Patchbay_heard_at_laws.HS_Source_and_groups -> (
      match env.source with
      | FC.Mod_keeper keeper_name ->
          dedup_addrs
            (env.source
             :: List.map
                  (fun gid -> FC.Mod_group gid)
                  (groups_of_keeper keeper_name))
      | FC.Mod_goal _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_group _ | FC.Mod_fusion _
  | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_utility _ -> [ env.source ])
  | Patchbay_heard_at_laws.HS_Source_and_keeper_groups -> (
      let keeper = heard_keeper_ref env in
      match keeper with
      | Some k ->
          dedup_addrs
            (env.source :: keeper_and_group_addrs ~groups_of_keeper k)
      | None -> [ env.source ]))
;;

let filter_matches_envelope filter (env : trigger_envelope) =
  match filter with
  | Filter_any -> true
  | Filter_verdict expected -> (
      match env.fact with
      | Verification_verdict { verdict = actual; producer = _ } ->
          equal_verdict expected actual
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_created | Task_transitioned _
      | Goal_phase_changed _ | Goal_criterion_reviewed | Addon_output_committed _
      | Addon_action_completed _ | Fusion_finished _ | Schedule_tick _ | Group_all_idle | Patch_stalled _
      | Barrier_released _ ->
          false)
  | Filter_tool_name expected -> (
      match env.fact with
      | Tool_called { tool_name }
      | Tool_succeeded { tool_name }
      | Tool_failed { tool_name } ->
          String.equal expected tool_name
      | Turn_closed | Task_submitted | Task_created
      | Task_transitioned _
      | Goal_phase_changed _ | Goal_criterion_reviewed | Verification_verdict _
      | Addon_output_committed _ | Addon_action_completed _ | Fusion_finished _
      | Schedule_tick _ | Group_all_idle | Patch_stalled _ | Barrier_released _ ->
          false)
  | Filter_goal_id expected ->
      List.exists
        (fun (r : FC.payload_ref) ->
          FC.equal_payload_ref_kind r.kind FC.Goal_ref
          && String.equal r.id expected)
        env.refs
  | Filter_has_ref expected ->
      List.exists
        (fun (r : FC.payload_ref) -> FC.equal_payload_ref_kind r.kind expected)
        env.refs

let payload_ref_digest (r : FC.payload_ref) =
  Printf.sprintf "%s:%d:%s@%d:%s"
    (FC.payload_ref_kind_to_string r.kind)
    (String.length r.id) r.id
    (String.length r.revision_digest) r.revision_digest

let causal_root_digest (r : causal_root) =
  Printf.sprintf "cause:%d:%s@%d:%s"
    (String.length r.root_event_id) r.root_event_id
    (String.length r.revision_digest) r.revision_digest

let envelope_revision_digest (env : trigger_envelope) =
  let parts =
    env.refs
    |> List.map payload_ref_digest
    |> List.sort_uniq String.compare
  in
  match parts with
  | [] -> (
      match
        env.causes
        |> List.map causal_root_digest
        |> List.sort_uniq String.compare
      with
      | [] -> Printf.sprintf "event:%d:%s" (String.length env.event_id) env.event_id
      | [ single ] -> single
      | many -> String.concat "|" many)
  | [ single ] -> single
  | many -> String.concat "|" many

let cable_edge (cable : cable) : Patchbay_bay_layout.cable_edge =
  { id = cable.id; from_jack = cable.from_jack; to_jack = cable.to_jack }

let patch_edges ~patch_id (cables : cable list) : FC.patch_edges =
  {
    patch_id;
    edges =
      List.map
        (fun (cable : cable) -> (cable.from_jack.owner, cable.to_jack.target))
        cables;
  }

type validation_error =
  | Empty_cable_id
  | Duplicate_cable_id of string
  | Invalid_steer_route of string
  | Duplicate_utility_id of string
  | Invalid_join_slots of { utility_id : string; reason : string }
  | Invalid_switch_branches of { utility_id : string; reason : string }
  | Invalid_jack of { cable_id : string; error : FC.jack_error }
  | Filter_ref_never_produced of {
      cable_id : string;
      required : FC.payload_ref_kind;
      produced : FC.payload_ref_kind list;
    }
  | Conflicting_tool_filter of {
      cable_id : string;
      source_tool : string;
      filter_tool : string;
    }
  | Turnless_cycle of FC.cycle_error

let validation_error_to_string = function
  | Empty_cable_id -> "cable id must not be empty"
  | Invalid_steer_route id ->
      Printf.sprintf "cable '%s': steer requires a direct add-on output to a Keeper inbox" id
  | Duplicate_cable_id id -> Printf.sprintf "duplicate cable id '%s'" id
  | Duplicate_utility_id id -> Printf.sprintf "duplicate utility id '%s'" id
  | Invalid_join_slots { utility_id; reason } ->
      Printf.sprintf "utility '%s' has invalid join slots: %s" utility_id reason
  | Invalid_switch_branches { utility_id; reason } ->
      Printf.sprintf "utility '%s' has invalid switch branches: %s" utility_id
        reason
  | Invalid_jack { cable_id; error } ->
      Printf.sprintf "cable '%s': %s" cable_id (FC.jack_error_to_string error)
  | Filter_ref_never_produced { cable_id; required; produced } ->
      let produced_s =
        match produced with
        | [] -> "none"
        | kinds ->
            kinds |> List.map FC.payload_ref_kind_to_string |> String.concat ", "
      in
      Printf.sprintf
        "cable '%s' filters on payload ref '%s' which the source port never produces (produces: %s)"
        cable_id
        (FC.payload_ref_kind_to_string required)
        produced_s
  | Conflicting_tool_filter { cable_id; source_tool; filter_tool } ->
      Printf.sprintf
        "cable '%s' originates at tool '%s' but filters for tool '%s'"
        cable_id source_tool filter_tool
  | Turnless_cycle error -> FC.cycle_error_to_string error

let is_blank s = String.equal (String.trim s) ""

let check_unique_non_blank names =
  if names = [] then
    Error "must declare at least one entry"
  else
    let rec loop seen = function
      | [] -> Ok ()
      | name :: rest ->
          if is_blank name then
            Error "entry name must not be blank"
          else if List.exists (String.equal name) seen then
            Error (Printf.sprintf "duplicate entry '%s'" name)
          else
            loop (name :: seen) rest
    in
    loop [] names

let validate_utility (utility_id, (spec : utility_spec)) =
  let utility_id = FC.slug_to_string utility_id in
  match spec with
  | `Join slots -> (
      match check_unique_non_blank slots with
      | Ok () -> []
      | Error reason -> [ Invalid_join_slots { utility_id; reason } ])
  | `Gate _ | `Fusion_seat _ -> []
  | `Switch branches -> (
      match check_unique_non_blank (List.map fst branches) with
      | Ok () -> []
      | Error reason -> [ Invalid_switch_branches { utility_id; reason } ])

let validate_filter_refs (cable : cable) =
  let required =
    match cable.filter with
    | Filter_has_ref kind -> Some kind
    | Filter_goal_id _ -> Some FC.Goal_ref
    | Filter_any | Filter_verdict _ | Filter_tool_name _ -> None
  in
  match required with
  | None -> []
  | Some required ->
      let produced = FC.produced_ref_kinds cable.from_jack.port in
      if List.exists (FC.equal_payload_ref_kind required) produced then
        []
      else
        [ Filter_ref_never_produced { cable_id = cable.id; required; produced } ]

let validate_tool_filter (cable : cable) =
  match (cable.from_jack.owner, cable.filter) with
  | FC.Mod_tool source_tool, Filter_tool_name filter_tool ->
      if String.equal source_tool filter_tool then
        []
      else
        [ Conflicting_tool_filter { cable_id = cable.id; source_tool; filter_tool } ]
  | ( FC.Mod_tool _,
      (Filter_any | Filter_verdict _ | Filter_goal_id _ | Filter_has_ref _) )
  | ( ( FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
      | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
 | FC.Mod_addon _
      | FC.Mod_utility _ ),
      ( Filter_any | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _
      | Filter_has_ref _ ) ) ->
      []

let validate_cable ~utilities (cable : cable) =
  let jack_errors = function
    | Ok () -> []
    | Error errors ->
        List.map (fun error -> Invalid_jack { cable_id = cable.id; error }) errors
  in
  let payload_errors =
    match FC.validate_cable_payload_refs cable.from_jack cable.to_jack with
    | Ok () -> []
    | Error error -> [ Invalid_jack { cable_id = cable.id; error } ]
  in
  jack_errors (FC.validate_out_jack ~utilities cable.from_jack)
  @ jack_errors (FC.validate_in_jack ~utilities cable.to_jack)
  @ payload_errors
  @ validate_filter_refs cable
  @ validate_tool_filter cable
  @ (if FC.equal_wake_mode cable.wake FC.Wake_steer
        && not (FC.allows_steer cable.from_jack cable.to_jack)
     then [Invalid_steer_route cable.id]
     else [])

let duplicates ~equal ids =
  let rec loop seen reported = function
    | [] -> List.rev reported
    | id :: rest ->
        if List.exists (equal id) seen then
          if List.exists (equal id) reported then
            loop seen reported rest
          else
            loop seen (id :: reported) rest
        else
          loop (id :: seen) reported rest
  in
  loop [] [] ids

let validate_graph ~patch_id ~utilities ~cables =
  let utility_errors =
    (duplicates ~equal:FC.equal_slug (List.map fst utilities)
    |> List.map (fun id -> Duplicate_utility_id (FC.slug_to_string id)))
    @ List.concat_map validate_utility utilities
  in
  let cable_ids = List.map (fun (cable : cable) -> cable.id) cables in
  let cable_id_errors =
    (if List.exists is_blank cable_ids then [ Empty_cable_id ] else [])
    @ (duplicates ~equal:String.equal
         (List.filter (fun id -> not (is_blank id)) cable_ids)
      |> List.map (fun id -> Duplicate_cable_id id))
  in
  let fc_utilities =
    List.map (fun (id, spec) -> (id, utility_kind_of_spec spec)) utilities
  in
  let cable_errors =
    List.concat_map (validate_cable ~utilities:fc_utilities) cables
  in
  let cycle_errors =
    match FC.validate_turnless_cycles [ patch_edges ~patch_id cables ] with
    | Ok () -> []
    | Error errors -> List.map (fun error -> Turnless_cycle error) errors
  in
  match utility_errors @ cable_id_errors @ cable_errors @ cycle_errors with
  | [] -> Ok ()
  | errors -> Error errors

let merge_causal_roots = Patchbay_causes.merge_causal_roots
let derived_output_causes = Patchbay_causes.derived_output_causes
