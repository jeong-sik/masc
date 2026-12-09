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

let all_goal_phases =
  [
    Goal_executing;
    Goal_verifying;
    Goal_awaiting_confirmation;
    Goal_completed;
    Goal_dropped;
    Goal_paused;
    Goal_blocked;
  ]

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
    all_goal_phases

let equal_goal_phase a b =
  String.equal (goal_phase_to_string a) (goal_phase_to_string b)

type trigger_fact =
  | Turn_opened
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
  | Artifact_published
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Group_all_idle
  | Patch_stalled
  | Barrier_released
  | Quorum_settled

let trigger_fact_to_string = function
  | Turn_opened -> "turn_opened"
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
  | Artifact_published -> "artifact_published"
  | Addon_output_committed { output_id } ->
      "addon_output_committed:" ^ output_id
  | Addon_action_completed { action_id } ->
      "addon_action_completed:" ^ action_id
  | Group_all_idle -> "group_all_idle"
  | Patch_stalled -> "patch_stalled"
  | Barrier_released -> "barrier_released"
  | Quorum_settled -> "quorum_settled"

let trigger_fact_of_string raw =
  let head, name =
    match String.index_opt raw ':' with
    | None -> (raw, None)
    | Some at ->
        ( String.sub raw 0 at,
          Some (String.sub raw (at + 1) (String.length raw - at - 1)) )
  in
  match (head, name) with
  | "turn_opened", None -> Some Turn_opened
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
  | "artifact_published", None -> Some Artifact_published
  | "addon_output_committed", Some output_id ->
      Some (Addon_output_committed { output_id })
  | "addon_action_completed", Some action_id ->
      Some (Addon_action_completed { action_id })
  | "group_all_idle", None -> Some Group_all_idle
  | "patch_stalled", None -> Some Patch_stalled
  | "barrier_released", None -> Some Barrier_released
  | "quorum_settled", None -> Some Quorum_settled
  | _, (None | Some _) -> None

type trigger_envelope = {
  event_id : string;
  source : FC.module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : FC.payload_ref list;
  actor : string option;
}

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

type utility_spec =
  [ `Join of string list
  | `Gate of gate_condition
  | `Switch of (string * cable_filter) list
  ]

let utility_kind_of_spec : utility_spec -> FC.utility_kind = function
  | `Join slots -> FC.Util_join slots
  | `Gate _ -> FC.Util_gate
  | `Switch branches -> FC.Util_switch (List.map fst branches)

let out_port_of_goal_phase = function
  | Goal_executing -> FC.Out_goal_executing
  | Goal_verifying -> FC.Out_goal_verifying
  | Goal_awaiting_confirmation -> FC.Out_goal_awaiting_confirmation
  | Goal_completed -> FC.Out_goal_completed
  | Goal_dropped -> FC.Out_goal_dropped
  | Goal_paused -> FC.Out_goal_paused
  | Goal_blocked -> FC.Out_goal_blocked

let out_ports_of_fact = function
  | Turn_opened | Quorum_settled -> []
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
  | Artifact_published -> [ FC.Out_artifact_published ]
  | Addon_output_committed { output_id } -> [ FC.Out_addon_output output_id ]
  | Addon_action_completed { action_id } ->
      [ FC.Out_addon_action_completed action_id ]
  | Group_all_idle -> [ FC.Out_group_all_idle ]
  | Patch_stalled -> [ FC.Out_stalled ]
  | Barrier_released -> [ FC.Out_utility_fire ]

let is_patch_stalled = function
  | Patch_stalled -> true
  | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Turn_closed | Task_submitted | Task_created | Task_transitioned _
  | Goal_phase_changed _ | Goal_criterion_reviewed
  | Verification_verdict _ | Artifact_published | Addon_output_committed _
  | Addon_action_completed _ | Group_all_idle | Barrier_released
  | Quorum_settled ->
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
      | FC.Mod_connector _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_artifacts
      | FC.Mod_candle | FC.Mod_utility _ )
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
  | FC.Mod_group _ | FC.Mod_fusion _ | FC.Mod_schedule _ | FC.Mod_connector _
  | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_artifacts | FC.Mod_candle
  | FC.Mod_utility _ -> Patchbay_heard_at_laws.SK_Other
;;

let heard_fact_class = function
  | Task_submitted -> Patchbay_heard_at_laws.FK_Task_submitted
  | Task_created -> Patchbay_heard_at_laws.FK_Task_created
  | Verification_verdict _ ->
      Patchbay_heard_at_laws.FK_Verification_verdict
  | Turn_closed -> Patchbay_heard_at_laws.FK_Turn_closed
  | Patch_stalled -> Patchbay_heard_at_laws.FK_Patch_stalled
  | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Task_transitioned _ | Goal_phase_changed _ | Goal_criterion_reviewed
  | Artifact_published | Addon_output_committed _ | Addon_action_completed _
  | Group_all_idle | Barrier_released | Quorum_settled -> Patchbay_heard_at_laws.FK_Other
;;

let heard_keeper_ref (env : trigger_envelope) =
  match env.source with
  | FC.Mod_tasks -> env.actor
  | FC.Mod_verifier -> (
      match env.fact with
      | Verification_verdict { producer; _ } -> producer
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_created | Task_transitioned _
      | Goal_phase_changed _ | Goal_criterion_reviewed | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Patch_stalled | Barrier_released | Quorum_settled -> None)
  | FC.Mod_goal _ | FC.Mod_board _ | FC.Mod_keeper _ | FC.Mod_group _
  | FC.Mod_fusion _ | FC.Mod_schedule _ | FC.Mod_connector _
  | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_artifacts | FC.Mod_candle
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
      | FC.Mod_goal _ | FC.Mod_board _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_group _ | FC.Mod_fusion _ | FC.Mod_schedule _ | FC.Mod_connector _
  | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_artifacts | FC.Mod_candle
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
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_created | Task_transitioned _
      | Goal_phase_changed _ | Goal_criterion_reviewed | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Filter_tool_name expected -> (
      match env.fact with
      | Tool_called { tool_name }
      | Tool_succeeded { tool_name }
      | Tool_failed { tool_name } ->
          String.equal expected tool_name
      | Turn_opened | Turn_closed | Task_submitted | Task_created
      | Task_transitioned _
      | Goal_phase_changed _ | Goal_criterion_reviewed | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Patch_stalled | Barrier_released | Quorum_settled ->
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

let all_idle_group (env : trigger_envelope) =
  match env.fact with
  | Group_all_idle -> (
      match env.source with
      | FC.Mod_group gid -> Some gid
      | FC.Mod_keeper _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
      | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_connector _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_artifacts
      | FC.Mod_candle | FC.Mod_utility _ ->
          None)
  | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Turn_closed | Task_submitted | Task_created | Task_transitioned _
  | Goal_phase_changed _ | Goal_criterion_reviewed | Verification_verdict _
  | Artifact_published | Addon_output_committed _ | Addon_action_completed _
  | Patch_stalled | Barrier_released | Quorum_settled ->
      None

let work_refs (refs : FC.payload_ref list) =
  List.filter
    (fun (r : FC.payload_ref) ->
      match r.kind with
      | FC.Task_ref | FC.Goal_ref -> true
      | FC.Verification_ref | FC.Artifact_ref | FC.Addon_output_ref
      | FC.Board_post_ref | FC.Turn_receipt_ref | FC.Fusion_run_ref
      | FC.Schedule_occurrence_ref | FC.Connector_message_ref
      | FC.Candle_event_ref ->
          false)
    refs

let envelope_revision_digest (env : trigger_envelope) =
  let parts =
    env.refs
    |> List.map (fun (r : FC.payload_ref) ->
           Printf.sprintf "%s:%d:%s@%d:%s"
             (FC.payload_ref_kind_to_string r.kind)
             (String.length r.id) r.id
             (String.length r.revision_digest) r.revision_digest)
    |> List.sort_uniq String.compare
  in
  match parts with
  | [] -> Printf.sprintf "event:%d:%s" (String.length env.event_id) env.event_id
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
  | `Gate _ -> []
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
      | FC.Mod_connector _ | FC.Mod_addon _ | FC.Mod_artifacts | FC.Mod_candle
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
