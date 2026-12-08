type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Artifact_ref
  | Addon_output_ref
  | Board_post_ref
  | Turn_receipt_ref

let all_payload_ref_kinds =
  [
    Task_ref;
    Goal_ref;
    Verification_ref;
    Artifact_ref;
    Addon_output_ref;
    Board_post_ref;
    Turn_receipt_ref;
  ]

let payload_ref_kind_to_string = function
  | Task_ref -> "task"
  | Goal_ref -> "goal"
  | Verification_ref -> "verification"
  | Artifact_ref -> "artifact"
  | Addon_output_ref -> "addon_output"
  | Board_post_ref -> "board_post"
  | Turn_receipt_ref -> "turn_receipt"

let payload_ref_kind_of_string = function
  | "task" -> Some Task_ref
  | "goal" -> Some Goal_ref
  | "verification" -> Some Verification_ref
  | "artifact" -> Some Artifact_ref
  | "addon_output" -> Some Addon_output_ref
  | "board_post" -> Some Board_post_ref
  | "turn_receipt" -> Some Turn_receipt_ref
  | _ -> None

let equal_payload_ref_kind a b =
  String.equal (payload_ref_kind_to_string a) (payload_ref_kind_to_string b)

type payload_ref = {
  kind : payload_ref_kind;
  id : string;
  revision_digest : string;
}

let equal_payload_ref a b =
  equal_payload_ref_kind a.kind b.kind
  && String.equal a.id b.id
  && String.equal a.revision_digest b.revision_digest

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

type domain_source =
  | Domain_tasks
  | Domain_goals
  | Domain_verifier
  | Domain_artifacts
  | Domain_board

let domain_source_to_string = function
  | Domain_tasks -> "tasks"
  | Domain_goals -> "goals"
  | Domain_verifier -> "verifier"
  | Domain_artifacts -> "artifacts"
  | Domain_board -> "board"

let domain_source_of_string = function
  | "tasks" -> Some Domain_tasks
  | "goals" -> Some Domain_goals
  | "verifier" -> Some Domain_verifier
  | "artifacts" -> Some Domain_artifacts
  | "board" -> Some Domain_board
  | _ -> None

let equal_domain_source a b =
  String.equal (domain_source_to_string a) (domain_source_to_string b)

type module_addr =
  | Mod_keeper of string
  | Mod_group of Keeper_group_config.id
  | Mod_addon of { run_id : string; installation_id : string }
  | Mod_tool of string
  | Mod_domain of domain_source
  | Mod_utility of string

let equal_module_addr a b =
  match (a, b) with
  | Mod_keeper x, Mod_keeper y -> String.equal x y
  | Mod_group x, Mod_group y -> Keeper_group_config.equal_id x y
  | ( Mod_addon { run_id = r1; installation_id = i1 },
      Mod_addon { run_id = r2; installation_id = i2 } ) ->
      String.equal r1 r2 && String.equal i1 i2
  | Mod_tool x, Mod_tool y -> String.equal x y
  | Mod_domain x, Mod_domain y -> equal_domain_source x y
  | Mod_utility x, Mod_utility y -> String.equal x y
  | ( Mod_keeper _,
      (Mod_group _ | Mod_addon _ | Mod_tool _ | Mod_domain _ | Mod_utility _) )
  | ( Mod_group _,
      (Mod_keeper _ | Mod_addon _ | Mod_tool _ | Mod_domain _ | Mod_utility _) )
  | ( Mod_addon _,
      (Mod_keeper _ | Mod_group _ | Mod_tool _ | Mod_domain _ | Mod_utility _) )
  | ( Mod_tool _,
      (Mod_keeper _ | Mod_group _ | Mod_addon _ | Mod_domain _ | Mod_utility _) )
  | ( Mod_domain _,
      (Mod_keeper _ | Mod_group _ | Mod_addon _ | Mod_tool _ | Mod_utility _) )
  | ( Mod_utility _,
      (Mod_keeper _ | Mod_group _ | Mod_addon _ | Mod_tool _ | Mod_domain _) ) ->
      false

let module_addr_to_string = function
  | Mod_keeper name -> "keeper:" ^ name
  | Mod_group id -> "group:" ^ Keeper_group_config.id_to_string id
  | Mod_addon { run_id; installation_id } ->
      Printf.sprintf "addon:%s/%s" run_id installation_id
  | Mod_tool name -> "tool:" ^ name
  | Mod_domain src -> "domain:" ^ domain_source_to_string src
  | Mod_utility id -> "utility:" ^ id

type trigger_fact =
  | Turn_opened
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Task_submitted
  | Task_transitioned of { to_status : string }
  | Goal_phase_changed of { to_phase : string }
  | Verification_verdict of verdict
  | Artifact_published
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Group_all_idle
  | Patch_stalled
  | Barrier_released
  | Quorum_settled

type trigger_envelope = {
  event_id : string;
  source : module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : payload_ref list;
  actor : string option;
}

type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : string }
  | Gate_group_has_idle of Keeper_group_config.id
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

type wake_mode =
  | Wake_now
  | Wake_at_tick
  | Wake_carry

let wake_mode_to_string = function
  | Wake_now -> "now"
  | Wake_at_tick -> "at_tick"
  | Wake_carry -> "carry"

let wake_mode_of_string = function
  | "now" -> Some Wake_now
  | "at_tick" -> Some Wake_at_tick
  | "carry" -> Some Wake_carry
  | _ -> None

let equal_wake_mode a b =
  match (a, b) with
  | Wake_now, Wake_now -> true
  | Wake_at_tick, Wake_at_tick -> true
  | Wake_carry, Wake_carry -> true
  | Wake_now, (Wake_at_tick | Wake_carry)
  | Wake_at_tick, (Wake_now | Wake_carry)
  | Wake_carry, (Wake_now | Wake_at_tick) ->
      false

type insert_point =
  | Before_turn
  | Before_tool of { tool_filter : string option }
  | After_tool of { tool_filter : string option }
  | Before_transition

type insert_decision =
  | Insert_continue
  | Insert_inject_context of payload_ref list
  | Insert_refuse of { reason : string }
  | Insert_require_approval of { reason : string }

type out_port =
  | Out_trigger_all
  | Out_task_submitted
  | Out_verdict_approved
  | Out_verdict_rejected
  | Out_artifact_published
  | Out_turn_closed
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_addon_output of string
  | Out_addon_action_completed of string
  | Out_group_all_idle
  | Out_stalled
  | Out_utility_fire
  | Out_switch_branch of string

let out_port_to_string = function
  | Out_trigger_all -> "all"
  | Out_task_submitted -> "task_submitted"
  | Out_verdict_approved -> "verdict_approved"
  | Out_verdict_rejected -> "verdict_rejected"
  | Out_artifact_published -> "artifact_published"
  | Out_turn_closed -> "turn_closed"
  | Out_tool_called -> "called"
  | Out_tool_succeeded -> "succeeded"
  | Out_tool_failed -> "failed"
  | Out_addon_output output_id -> output_id
  | Out_addon_action_completed action_id -> "action_completed:" ^ action_id
  | Out_group_all_idle -> "all_idle"
  | Out_stalled -> "stalled"
  | Out_utility_fire -> "fire"
  | Out_switch_branch branch -> "branch:" ^ branch

let equal_out_port a b =
  match (a, b) with
  | Out_trigger_all, Out_trigger_all -> true
  | Out_task_submitted, Out_task_submitted -> true
  | Out_verdict_approved, Out_verdict_approved -> true
  | Out_verdict_rejected, Out_verdict_rejected -> true
  | Out_artifact_published, Out_artifact_published -> true
  | Out_turn_closed, Out_turn_closed -> true
  | Out_tool_called, Out_tool_called -> true
  | Out_tool_succeeded, Out_tool_succeeded -> true
  | Out_tool_failed, Out_tool_failed -> true
  | Out_addon_output x, Out_addon_output y -> String.equal x y
  | Out_addon_action_completed x, Out_addon_action_completed y ->
      String.equal x y
  | Out_group_all_idle, Out_group_all_idle -> true
  | Out_stalled, Out_stalled -> true
  | Out_utility_fire, Out_utility_fire -> true
  | Out_switch_branch x, Out_switch_branch y -> String.equal x y
  | ( Out_trigger_all,
      ( Out_task_submitted | Out_verdict_approved | Out_verdict_rejected
      | Out_artifact_published | Out_turn_closed | Out_tool_called
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_task_submitted,
      ( Out_trigger_all | Out_verdict_approved | Out_verdict_rejected
      | Out_artifact_published | Out_turn_closed | Out_tool_called
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_verdict_approved,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_rejected
      | Out_artifact_published | Out_turn_closed | Out_tool_called
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_verdict_rejected,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_artifact_published | Out_turn_closed | Out_tool_called
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_artifact_published,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_turn_closed | Out_tool_called
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_turn_closed,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_tool_called
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_tool_called,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_tool_succeeded,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_failed | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_tool_failed,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_addon_output _
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_addon_output _,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_tool_failed
      | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_addon_action_completed _,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_tool_failed
      | Out_addon_output _ | Out_group_all_idle | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_group_all_idle,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_tool_failed
      | Out_addon_output _ | Out_addon_action_completed _ | Out_stalled
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_stalled,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_tool_failed
      | Out_addon_output _ | Out_addon_action_completed _ | Out_group_all_idle
      | Out_utility_fire | Out_switch_branch _ ) )
  | ( Out_utility_fire,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_tool_failed
      | Out_addon_output _ | Out_addon_action_completed _ | Out_group_all_idle
      | Out_stalled | Out_switch_branch _ ) )
  | ( Out_switch_branch _,
      ( Out_trigger_all | Out_task_submitted | Out_verdict_approved
      | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
      | Out_tool_called | Out_tool_succeeded | Out_tool_failed
      | Out_addon_output _ | Out_addon_action_completed _ | Out_group_all_idle
      | Out_stalled | Out_utility_fire ) ) ->
      false

type out_jack = {
  owner : module_addr;
  port : out_port;
}

type in_port =
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum of int
  | In_addon_refresh
  | In_addon_act of string
  | In_utility_slot of string
  | In_utility_trigger

let in_port_to_string = function
  | In_keeper_inbox -> "inbox"
  | In_group_dispatch_one -> "dispatch_one"
  | In_group_route_owner -> "route_owner"
  | In_group_broadcast -> "broadcast"
  | In_group_quorum k -> Printf.sprintf "quorum:%d" k
  | In_addon_refresh -> "refresh"
  | In_addon_act action_id -> "act:" ^ action_id
  | In_utility_slot slot -> "slot:" ^ slot
  | In_utility_trigger -> "trigger"

let equal_in_port a b =
  match (a, b) with
  | In_keeper_inbox, In_keeper_inbox -> true
  | In_group_dispatch_one, In_group_dispatch_one -> true
  | In_group_route_owner, In_group_route_owner -> true
  | In_group_broadcast, In_group_broadcast -> true
  | In_group_quorum x, In_group_quorum y -> Int.equal x y
  | In_addon_refresh, In_addon_refresh -> true
  | In_addon_act x, In_addon_act y -> String.equal x y
  | In_utility_slot x, In_utility_slot y -> String.equal x y
  | In_utility_trigger, In_utility_trigger -> true
  | ( In_keeper_inbox,
      ( In_group_dispatch_one | In_group_route_owner | In_group_broadcast
      | In_group_quorum _ | In_addon_refresh | In_addon_act _
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_group_dispatch_one,
      ( In_keeper_inbox | In_group_route_owner | In_group_broadcast
      | In_group_quorum _ | In_addon_refresh | In_addon_act _
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_group_route_owner,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_broadcast
      | In_group_quorum _ | In_addon_refresh | In_addon_act _
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_group_broadcast,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
      | In_group_quorum _ | In_addon_refresh | In_addon_act _
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_group_quorum _,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
      | In_group_broadcast | In_addon_refresh | In_addon_act _
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_addon_refresh,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
      | In_group_broadcast | In_group_quorum _ | In_addon_act _
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_addon_act _,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
      | In_group_broadcast | In_group_quorum _ | In_addon_refresh
      | In_utility_slot _ | In_utility_trigger ) )
  | ( In_utility_slot _,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
      | In_group_broadcast | In_group_quorum _ | In_addon_refresh
      | In_addon_act _ | In_utility_trigger ) )
  | ( In_utility_trigger,
      ( In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
      | In_group_broadcast | In_group_quorum _ | In_addon_refresh
      | In_addon_act _ | In_utility_slot _ ) ) ->
      false

type in_jack = {
  target : module_addr;
  port : in_port;
}

type cable_filter =
  | Filter_any
  | Filter_verdict of verdict
  | Filter_tool_name of string
  | Filter_goal_id of string
  | Filter_has_ref of payload_ref_kind

type cable = {
  id : string;
  from_jack : out_jack;
  to_jack : in_jack;
  wake : wake_mode;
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
  | `Group of Keeper_group_config.id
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

let produced_ref_kinds = function
  | Out_task_submitted -> [ Task_ref; Goal_ref ]
  | Out_verdict_approved | Out_verdict_rejected ->
      [ Verification_ref; Task_ref; Goal_ref; Artifact_ref ]
  | Out_artifact_published -> [ Artifact_ref; Task_ref; Goal_ref ]
  | Out_addon_output _ -> [ Addon_output_ref ]
  | Out_group_all_idle -> []
  | Out_turn_closed | Out_tool_called | Out_tool_succeeded | Out_tool_failed
  | Out_addon_action_completed _ | Out_stalled | Out_trigger_all
  | Out_utility_fire | Out_switch_branch _ ->
      all_payload_ref_kinds

let required_ref_kinds = function
  | In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
  | In_group_broadcast | In_group_quorum _ | In_addon_refresh | In_addon_act _
  | In_utility_slot _ | In_utility_trigger ->
      []

let out_port_matches_fact port fact =
  match port with
  | Out_trigger_all -> (
      match fact with
      | Patch_stalled -> false
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Barrier_released | Quorum_settled ->
          true)
  | Out_switch_branch _ -> false
  | Out_task_submitted -> (
      match fact with
      | Task_submitted -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_transitioned _ | Goal_phase_changed _
      | Verification_verdict _ | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_verdict_approved -> (
      match fact with
      | Verification_verdict Verdict_approved -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _
      | Verification_verdict Verdict_rejected
      | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_verdict_rejected -> (
      match fact with
      | Verification_verdict Verdict_rejected -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _
      | Verification_verdict Verdict_approved
      | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_artifact_published -> (
      match fact with
      | Artifact_published -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Patch_stalled | Barrier_released | Quorum_settled ->
          false)
  | Out_turn_closed -> (
      match fact with
      | Turn_closed -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Task_submitted | Task_transitioned _ | Goal_phase_changed _
      | Verification_verdict _ | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_tool_called -> (
      match fact with
      | Tool_called _ -> true
      | Turn_opened | Tool_succeeded _ | Tool_failed _ | Turn_closed
      | Task_submitted | Task_transitioned _ | Goal_phase_changed _
      | Verification_verdict _ | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_tool_succeeded -> (
      match fact with
      | Tool_succeeded _ -> true
      | Turn_opened | Tool_called _ | Tool_failed _ | Turn_closed
      | Task_submitted | Task_transitioned _ | Goal_phase_changed _
      | Verification_verdict _ | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_tool_failed -> (
      match fact with
      | Tool_failed _ -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Turn_closed
      | Task_submitted | Task_transitioned _ | Goal_phase_changed _
      | Verification_verdict _ | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_addon_output expected -> (
      match fact with
      | Addon_output_committed { output_id } -> String.equal expected output_id
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_addon_action_completed expected -> (
      match fact with
      | Addon_action_completed { action_id } -> String.equal expected action_id
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_group_all_idle -> (
      match fact with
      | Group_all_idle -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Out_stalled -> (
      match fact with
      | Patch_stalled -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Barrier_released | Quorum_settled ->
          false)
  | Out_utility_fire -> (
      match fact with
      | Barrier_released -> true
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Patch_stalled | Quorum_settled ->
          false)

let filter_matches_envelope filter (env : trigger_envelope) =
  match filter with
  | Filter_any -> true
  | Filter_verdict expected -> (
      match env.fact with
      | Verification_verdict actual -> equal_verdict expected actual
      | Turn_opened | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Artifact_published | Addon_output_committed _
      | Addon_action_completed _ | Group_all_idle | Patch_stalled
      | Barrier_released | Quorum_settled ->
          false)
  | Filter_tool_name expected -> (
      match env.fact with
      | Tool_called { tool_name }
      | Tool_succeeded { tool_name }
      | Tool_failed { tool_name } ->
          String.equal expected tool_name
      | Turn_opened | Turn_closed | Task_submitted | Task_transitioned _
      | Goal_phase_changed _ | Verification_verdict _ | Artifact_published
      | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle
      | Patch_stalled | Barrier_released | Quorum_settled ->
          false)
  | Filter_goal_id expected ->
      List.exists
        (fun (r : payload_ref) ->
          equal_payload_ref_kind r.kind Goal_ref && String.equal r.id expected)
        env.refs
  | Filter_has_ref expected ->
      List.exists
        (fun (r : payload_ref) -> equal_payload_ref_kind r.kind expected)
        env.refs

let envelope_revision_digest (env : trigger_envelope) =
  let parts =
    env.refs
    |> List.map (fun (r : payload_ref) ->
           Printf.sprintf "%s:%d:%s@%d:%s"
             (payload_ref_kind_to_string r.kind)
             (String.length r.id) r.id
             (String.length r.revision_digest) r.revision_digest)
    |> List.sort_uniq String.compare
  in
  match parts with
  | [] -> Printf.sprintf "event:%d:%s" (String.length env.event_id) env.event_id
  | [ single ] -> single
  | many -> String.concat "|" many

type validation_error =
  | Empty_cable_id
  | Duplicate_cable_id of string
  | Empty_utility_id
  | Duplicate_utility_id of string
  | Invalid_join_slots of { utility_id : string; reason : string }
  | Invalid_switch_branches of { utility_id : string; reason : string }
  | Invalid_quorum of { cable_id : string; required : int }
  | Empty_port_identifier of { cable_id : string; detail : string }
  | Incompatible_module_port of { cable_id : string; detail : string }
  | Undeclared_utility of { cable_id : string; utility_id : string }
  | Undeclared_join_slot of {
      cable_id : string;
      utility_id : string;
      slot : string;
    }
  | Undeclared_switch_branch of {
      cable_id : string;
      utility_id : string;
      branch : string;
    }
  | Incompatible_payload_ref of {
      cable_id : string;
      required : payload_ref_kind;
      produced : payload_ref_kind list;
    }
  | Combinational_utility_cycle of string list
  | Turnless_addon_cycle of string list
  | Conflicting_tool_filter of {
      cable_id : string;
      source_tool : string;
      filter_tool : string;
    }

let validation_error_to_string = function
  | Empty_cable_id -> "cable id must not be empty"
  | Duplicate_cable_id id -> Printf.sprintf "duplicate cable id '%s'" id
  | Empty_utility_id -> "utility id must not be empty"
  | Duplicate_utility_id id -> Printf.sprintf "duplicate utility id '%s'" id
  | Invalid_join_slots { utility_id; reason } ->
      Printf.sprintf "utility '%s' has invalid join slots: %s" utility_id reason
  | Invalid_switch_branches { utility_id; reason } ->
      Printf.sprintf "utility '%s' has invalid switch branches: %s" utility_id
        reason
  | Invalid_quorum { cable_id; required } ->
      Printf.sprintf "cable '%s' quorum must be >= 1, got %d" cable_id required
  | Empty_port_identifier { cable_id; detail } ->
      Printf.sprintf "cable '%s' has empty identifier: %s" cable_id detail
  | Incompatible_module_port { cable_id; detail } ->
      Printf.sprintf "cable '%s' incompatible module/port: %s" cable_id detail
  | Undeclared_utility { cable_id; utility_id } ->
      Printf.sprintf "cable '%s' references undeclared utility '%s'" cable_id
        utility_id
  | Undeclared_join_slot { cable_id; utility_id; slot } ->
      Printf.sprintf "cable '%s' references undeclared slot '%s' on join '%s'"
        cable_id slot utility_id
  | Undeclared_switch_branch { cable_id; utility_id; branch } ->
      Printf.sprintf
        "cable '%s' references undeclared branch '%s' on switch '%s'" cable_id
        branch utility_id
  | Incompatible_payload_ref { cable_id; required; produced } ->
      let produced_s =
        match produced with
        | [] -> "none"
        | ks ->
            ks |> List.map payload_ref_kind_to_string |> String.concat ", "
      in
      Printf.sprintf
        "cable '%s' requires payload ref '%s' which source port never produces (produces: %s)"
        cable_id
        (payload_ref_kind_to_string required)
        produced_s
  | Combinational_utility_cycle path ->
      Printf.sprintf "0-delay combinational utility cycle detected: %s"
        (String.concat " -> " path)
  | Turnless_addon_cycle path ->
      Printf.sprintf
        "turnless add-on cycle detected (must traverse a keeper or group): %s"
        (String.concat " -> " path)
  | Conflicting_tool_filter { cable_id; source_tool; filter_tool } ->
      Printf.sprintf
        "cable '%s' originates at tool '%s' but filters for tool '%s'"
        cable_id source_tool filter_tool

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

type union_node =
  | Union_utility of { patch_id : string; utility_id : string }
  | Union_addon of { run_id : string; installation_id : string }

let compare_union_node a b =
  match (a, b) with
  | ( Union_utility { patch_id = p1; utility_id = u1 },
      Union_utility { patch_id = p2; utility_id = u2 } ) ->
      let cp = String.compare p1 p2 in
      if cp <> 0 then cp else String.compare u1 u2
  | Union_utility _, Union_addon _ -> -1
  | Union_addon _, Union_utility _ -> 1
  | ( Union_addon { run_id = r1; installation_id = i1 },
      Union_addon { run_id = r2; installation_id = i2 } ) ->
      let cr = String.compare r1 r2 in
      if cr <> 0 then cr else String.compare i1 i2

let equal_union_node a b = compare_union_node a b = 0

module Union_node_key = struct
  type t = union_node

  let compare = compare_union_node
end

module Union_node_map = Map.Make (Union_node_key)
module Union_node_set = Set.Make (Union_node_key)

let union_node_of_addr ~patch_id ~util_tbl = function
  | Mod_utility uid ->
      if Hashtbl.mem util_tbl uid then
        Some (Union_utility { patch_id; utility_id = uid })
      else
        None
  | Mod_addon { run_id; installation_id } ->
      if (not (is_blank run_id)) && not (is_blank installation_id) then
        Some (Union_addon { run_id; installation_id })
      else
        None
  | Mod_keeper _ | Mod_group _ | Mod_tool _ | Mod_domain _ -> None

let pop_queue = function
  | x :: xs, back -> Some (x, (xs, back))
  | [], [] -> None
  | [], back -> (
      match List.rev back with
      | x :: xs -> Some (x, (xs, []))
      | [] -> None)

let bfs_witness_cycle ~scc_set ~neighbors_of start =
  let reconstruct_from curr pred =
    let rec climb acc node =
      if equal_union_node node start then
        start :: acc
      else
        match Union_node_map.find_opt node pred with
        | None -> start :: acc
        | Some parent -> climb (node :: acc) parent
    in
    climb [ start ] curr
  in
  let rec loop queue pred =
    match pop_queue queue with
    | None -> [ start; start ]
    | Some (curr, rest) ->
        let nexts =
          neighbors_of curr
          |> List.filter (fun w -> Union_node_set.mem w scc_set)
        in
        let rec scan (front, back) p = function
          | [] -> loop (front, back) p
          | w :: ws ->
              if equal_union_node w start then
                reconstruct_from curr p
              else if Union_node_map.mem w p then
                scan (front, back) p ws
              else
                scan (front, w :: back) (Union_node_map.add w curr p) ws
        in
        scan rest pred nexts
  in
  loop ([ start ], []) Union_node_map.empty

type cyclic_scc = {
  scc_patch_ids : string list;
  witness : union_node list;
}

let compare_string_list a b = List.compare String.compare a b
let compare_node_list a b = List.compare compare_union_node a b

let find_turnless_sccs ~nodes ~adj =
  let sorted_nodes = List.sort_uniq compare_union_node nodes in
  let neighbors_of node =
    match Union_node_map.find_opt node adj with
    | None -> []
    | Some es -> es |> List.map fst |> List.sort_uniq compare_union_node
  in
  let next_index = ref 0 in
  let index_map = ref Union_node_map.empty in
  let lowlink_map = ref Union_node_map.empty in
  let on_stack = ref Union_node_set.empty in
  let stack = ref [] in
  let raw_sccs = ref [] in
  let rec strongconnect v =
    let idx = !next_index in
    incr next_index;
    index_map := Union_node_map.add v idx !index_map;
    lowlink_map := Union_node_map.add v idx !lowlink_map;
    stack := v :: !stack;
    on_stack := Union_node_set.add v !on_stack;
    List.iter
      (fun w ->
        match Union_node_map.find_opt w !index_map with
        | None ->
            strongconnect w;
            let lv = Union_node_map.find v !lowlink_map in
            let lw = Union_node_map.find w !lowlink_map in
            if lw < lv then lowlink_map := Union_node_map.add v lw !lowlink_map
        | Some w_idx ->
            if Union_node_set.mem w !on_stack then
              let lv = Union_node_map.find v !lowlink_map in
              if w_idx < lv then
                lowlink_map := Union_node_map.add v w_idx !lowlink_map)
      (neighbors_of v);
    if Union_node_map.find v !lowlink_map = idx then (
      let rec pop acc =
        match !stack with
        | [] -> acc
        | w :: rest ->
            stack := rest;
            on_stack := Union_node_set.remove w !on_stack;
            let acc' = w :: acc in
            if equal_union_node w v then acc' else pop acc'
      in
      let component = List.sort compare_union_node (pop []) in
      raw_sccs := component :: !raw_sccs)
  in
  List.iter
    (fun v -> if not (Union_node_map.mem v !index_map) then strongconnect v)
    sorted_nodes;
  let build_cyclic = function
    | [] -> None
    | [ u ] ->
        if List.exists (equal_union_node u) (neighbors_of u) then
          let pids =
            match Union_node_map.find_opt u adj with
            | None -> []
            | Some es ->
                es
                |> List.filter_map (fun (dst, pid) ->
                       if equal_union_node dst u then Some pid else None)
                |> List.sort_uniq String.compare
          in
          Some { scc_patch_ids = pids; witness = [ u; u ] }
        else
          None
    | (start :: _ :: _) as scc ->
        let scc_set = Union_node_set.of_list scc in
        let pids =
          List.concat_map
            (fun u ->
              match Union_node_map.find_opt u adj with
              | None -> []
              | Some es ->
                  List.filter_map
                    (fun (dst, pid) ->
                      if Union_node_set.mem dst scc_set then Some pid else None)
                    es)
            scc
          |> List.sort_uniq String.compare
        in
        let witness = bfs_witness_cycle ~scc_set ~neighbors_of start in
        Some { scc_patch_ids = pids; witness }
  in
  !raw_sccs |> List.filter_map build_cyclic
  |> List.sort (fun a b ->
         let cp = compare_string_list a.scc_patch_ids b.scc_patch_ids in
         if cp <> 0 then cp else compare_node_list a.witness b.witness)

let single_patch_node_label ~with_utility_prefix = function
  | Union_utility { utility_id; _ } ->
      if with_utility_prefix then "utility:" ^ utility_id else utility_id
  | Union_addon { run_id; installation_id } ->
      Printf.sprintf "addon:%s/%s" run_id installation_id

let union_node_label = function
  | Union_utility { patch_id; utility_id } ->
      Printf.sprintf "utility:%s/%s" patch_id utility_id
  | Union_addon { run_id; installation_id } ->
      Printf.sprintf "addon:%s/%s" run_id installation_id

type cross_patch_cycle = {
  patch_ids : string list;
  path : string list;
}

let cross_patch_cycle_to_string ?for_patch_id (cycle : cross_patch_cycle) =
  let path_s = String.concat " -> " cycle.path in
  match for_patch_id with
  | Some self -> (
      let peers =
        List.filter (fun pid -> not (String.equal pid self)) cycle.patch_ids
      in
      match peers with
      | [] ->
          Printf.sprintf "turnless add-on/utility cycle in patch '%s': %s" self
            path_s
      | _ :: _ ->
          let peers_s =
            peers |> List.map (Printf.sprintf "'%s'") |> String.concat ", "
          in
          Printf.sprintf
            "cross-patch turnless cycle involving patch '%s' conflicts with patch(es) %s (must traverse a keeper or group): %s"
            self peers_s path_s)
  | None ->
      let ids_s =
        cycle.patch_ids |> List.map (Printf.sprintf "'%s'") |> String.concat ", "
      in
      Printf.sprintf
        "cross-patch turnless cycle across patch(es) %s (must traverse a keeper or group): %s"
        ids_s path_s

let build_union_graph entries =
  let nodes = ref [] in
  let adj = ref Union_node_map.empty in
  List.iter
    (fun (patch_id, utilities, cables) ->
      let util_tbl : (string, unit) Hashtbl.t =
        Hashtbl.create (List.length utilities + 1)
      in
      List.iter
        (fun (uid, (_spec : utility_spec)) ->
          if not (is_blank uid) then Hashtbl.replace util_tbl uid ())
        utilities;
      List.iter
        (fun (cable : cable) ->
          match
            ( union_node_of_addr ~patch_id ~util_tbl cable.from_jack.owner,
              union_node_of_addr ~patch_id ~util_tbl cable.to_jack.target )
          with
          | Some src, Some dst ->
              nodes := src :: dst :: !nodes;
              let prev =
                Option.value (Union_node_map.find_opt src !adj) ~default:[]
              in
              adj := Union_node_map.add src ((dst, patch_id) :: prev) !adj
          | Some _, None | None, Some _ | None, None -> ())
        cables)
    entries;
  (!nodes, !adj)

let validate_patch_union entries =
  let nodes, adj = build_union_graph entries in
  match find_turnless_sccs ~nodes ~adj with
  | [] -> Ok ()
  | sccs ->
      Error
        (List.map
           (fun s ->
             {
               patch_ids = s.scc_patch_ids;
               path = List.map union_node_label s.witness;
             })
           sccs)

let validate_module_addr ~cable_id ~side addr =
  match addr with
  | Mod_keeper name ->
      if is_blank name then
        [ Empty_port_identifier { cable_id; detail = side ^ " keeper name" } ]
      else
        []
  | Mod_group _ | Mod_domain _ -> []
  | Mod_addon { run_id; installation_id } ->
      let e1 =
        if is_blank run_id then
          [ Empty_port_identifier { cable_id; detail = side ^ " addon run_id" } ]
        else
          []
      in
      let e2 =
        if is_blank installation_id then
          [
            Empty_port_identifier
              { cable_id; detail = side ^ " addon installation_id" };
          ]
        else
          []
      in
      e1 @ e2
  | Mod_tool name ->
      if is_blank name then
        [ Empty_port_identifier { cable_id; detail = side ^ " tool name" } ]
      else
        []
  | Mod_utility uid ->
      if is_blank uid then
        [ Empty_port_identifier { cable_id; detail = side ^ " utility id" } ]
      else
        []

let validate_out_jack ~cable_id ~util_tbl (jack : out_jack) =
  let addr_errs = validate_module_addr ~cable_id ~side:"from" jack.owner in
  let port_errs =
    match (jack.owner, jack.port) with
    | Mod_keeper _, (Out_trigger_all | Out_task_submitted | Out_verdict_approved
                    | Out_verdict_rejected | Out_artifact_published
                    | Out_turn_closed | Out_stalled) ->
        []
    | Mod_keeper _, (Out_tool_called | Out_tool_succeeded | Out_tool_failed
                    | Out_addon_output _ | Out_addon_action_completed _
                    | Out_group_all_idle | Out_utility_fire
                    | Out_switch_branch _) ->
        [
          Incompatible_module_port
            {
              cable_id;
              detail =
                Printf.sprintf "keeper does not expose out.%s"
                  (out_port_to_string jack.port);
            };
        ]
    | Mod_group _, (Out_trigger_all | Out_task_submitted | Out_verdict_approved
                   | Out_verdict_rejected | Out_artifact_published
                   | Out_turn_closed | Out_group_all_idle | Out_stalled) ->
        []
    | Mod_group _, (Out_tool_called | Out_tool_succeeded | Out_tool_failed
                   | Out_addon_output _ | Out_addon_action_completed _
                   | Out_utility_fire | Out_switch_branch _) ->
        [
          Incompatible_module_port
            {
              cable_id;
              detail =
                Printf.sprintf "group does not expose out.%s"
                  (out_port_to_string jack.port);
            };
        ]
    | Mod_addon _, Out_trigger_all -> []
    | Mod_addon _, Out_addon_output output_id ->
        if is_blank output_id then
          [ Empty_port_identifier { cable_id; detail = "addon output_id" } ]
        else if String.equal output_id "all" then
          [
            Incompatible_module_port
              {
                cable_id;
                detail = "addon output_id 'all' is reserved; use out.all";
              };
          ]
        else if String.starts_with ~prefix:"action_completed:" output_id then
          [
            Incompatible_module_port
              {
                cable_id;
                detail =
                  Printf.sprintf
                    "addon output_id '%s' is reserved; use out.action_completed:<action_id>"
                    output_id;
              };
          ]
        else
          []
    | Mod_addon _, Out_addon_action_completed action_id ->
        if is_blank action_id then
          [ Empty_port_identifier { cable_id; detail = "addon action_id" } ]
        else
          []
    | Mod_addon _, (Out_task_submitted | Out_verdict_approved
                   | Out_verdict_rejected | Out_artifact_published
                   | Out_turn_closed | Out_tool_called | Out_tool_succeeded
                   | Out_tool_failed | Out_group_all_idle | Out_stalled
                   | Out_utility_fire | Out_switch_branch _) ->
        [
          Incompatible_module_port
            {
              cable_id;
              detail =
                Printf.sprintf "addon does not expose out.%s"
                  (out_port_to_string jack.port);
            };
        ]
    | Mod_tool _, (Out_trigger_all | Out_tool_called | Out_tool_succeeded
                  | Out_tool_failed) ->
        []
    | Mod_tool _, (Out_task_submitted | Out_verdict_approved
                  | Out_verdict_rejected | Out_artifact_published
                  | Out_turn_closed | Out_addon_output _
                  | Out_addon_action_completed _ | Out_group_all_idle
                  | Out_stalled | Out_utility_fire | Out_switch_branch _) ->
        [
          Incompatible_module_port
            {
              cable_id;
              detail =
                Printf.sprintf "tool does not expose out.%s"
                  (out_port_to_string jack.port);
            };
        ]
    | Mod_domain src, port ->
        let allowed =
          match (src, port) with
          | ( ( Domain_tasks | Domain_goals | Domain_verifier | Domain_artifacts
              | Domain_board ),
              Out_trigger_all ) ->
              true
          | Domain_tasks, Out_task_submitted -> true
          | Domain_verifier, (Out_verdict_approved | Out_verdict_rejected) ->
              true
          | Domain_artifacts, Out_artifact_published -> true
          | ( Domain_tasks,
              ( Out_verdict_approved | Out_verdict_rejected
              | Out_artifact_published | Out_turn_closed | Out_tool_called
              | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
              | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
              | Out_utility_fire | Out_switch_branch _ ) )
          | ( Domain_verifier,
              ( Out_task_submitted | Out_artifact_published | Out_turn_closed
              | Out_tool_called | Out_tool_succeeded | Out_tool_failed
              | Out_addon_output _ | Out_addon_action_completed _
              | Out_group_all_idle | Out_stalled | Out_utility_fire
              | Out_switch_branch _ ) )
          | ( Domain_artifacts,
              ( Out_task_submitted | Out_verdict_approved | Out_verdict_rejected
              | Out_turn_closed | Out_tool_called | Out_tool_succeeded
              | Out_tool_failed | Out_addon_output _
              | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
              | Out_utility_fire | Out_switch_branch _ ) )
          | ( (Domain_goals | Domain_board),
              ( Out_task_submitted | Out_verdict_approved | Out_verdict_rejected
              | Out_artifact_published | Out_turn_closed | Out_tool_called
              | Out_tool_succeeded | Out_tool_failed | Out_addon_output _
              | Out_addon_action_completed _ | Out_group_all_idle | Out_stalled
              | Out_utility_fire | Out_switch_branch _ ) ) ->
              false
        in
        if allowed then
          []
        else
          [
            Incompatible_module_port
              {
                cable_id;
                detail =
                  Printf.sprintf "domain:%s does not expose out.%s"
                    (domain_source_to_string src)
                    (out_port_to_string port);
              };
          ]
    | Mod_utility uid, port -> (
        if is_blank uid then
          []
        else
          match Hashtbl.find_opt util_tbl uid with
          | None -> [ Undeclared_utility { cable_id; utility_id = uid } ]
          | Some (`Join _) | Some (`Gate _) -> (
              match port with
              | Out_utility_fire -> []
              | Out_trigger_all | Out_task_submitted | Out_verdict_approved
              | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
              | Out_tool_called | Out_tool_succeeded | Out_tool_failed
              | Out_addon_output _ | Out_addon_action_completed _
              | Out_group_all_idle | Out_stalled | Out_switch_branch _ ->
                  [
                    Incompatible_module_port
                      {
                        cable_id;
                        detail =
                          Printf.sprintf
                            "join/gate utility '%s' only exposes out.fire, got out.%s"
                            uid (out_port_to_string port);
                      };
                  ])
          | Some (`Switch branches) -> (
              match port with
              | Out_switch_branch branch ->
                  if is_blank branch then
                    [
                      Empty_port_identifier
                        { cable_id; detail = "switch branch name" };
                    ]
                  else if
                    List.exists (fun (b, _) -> String.equal b branch) branches
                  then
                    []
                  else
                    [
                      Undeclared_switch_branch
                        { cable_id; utility_id = uid; branch };
                    ]
              | Out_trigger_all | Out_task_submitted | Out_verdict_approved
              | Out_verdict_rejected | Out_artifact_published | Out_turn_closed
              | Out_tool_called | Out_tool_succeeded | Out_tool_failed
              | Out_addon_output _ | Out_addon_action_completed _
              | Out_group_all_idle | Out_stalled | Out_utility_fire ->
                  [
                    Incompatible_module_port
                      {
                        cable_id;
                        detail =
                          Printf.sprintf
                            "switch utility '%s' only exposes out.branch:<name>, got out.%s"
                            uid (out_port_to_string port);
                      };
                  ]))
  in
  addr_errs @ port_errs

let validate_in_jack ~cable_id ~util_tbl (jack : in_jack) =
  let addr_errs = validate_module_addr ~cable_id ~side:"to" jack.target in
  let port_errs =
    match jack.target with
    | Mod_keeper _ -> (
        match jack.port with
        | In_keeper_inbox -> []
        | In_group_dispatch_one | In_group_route_owner | In_group_broadcast
        | In_group_quorum _ | In_addon_refresh | In_addon_act _
        | In_utility_slot _ | In_utility_trigger ->
            [
              Incompatible_module_port
                {
                  cable_id;
                  detail =
                    Printf.sprintf "keeper only exposes in.inbox, got in.%s"
                      (in_port_to_string jack.port);
                };
            ])
    | Mod_group _ -> (
        match jack.port with
        | In_group_dispatch_one | In_group_route_owner | In_group_broadcast ->
            []
        | In_group_quorum k ->
            if k < 1 then [ Invalid_quorum { cable_id; required = k } ] else []
        | In_keeper_inbox | In_addon_refresh | In_addon_act _
        | In_utility_slot _ | In_utility_trigger ->
            [
              Incompatible_module_port
                {
                  cable_id;
                  detail =
                    Printf.sprintf "group does not expose in.%s"
                      (in_port_to_string jack.port);
                };
            ])
    | Mod_addon _ -> (
        match jack.port with
        | In_addon_refresh -> []
        | In_addon_act action_id ->
            if is_blank action_id then
              [
                Empty_port_identifier { cable_id; detail = "addon action_id" };
              ]
            else
              []
        | In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
        | In_group_broadcast | In_group_quorum _ | In_utility_slot _
        | In_utility_trigger ->
            [
              Incompatible_module_port
                {
                  cable_id;
                  detail =
                    Printf.sprintf
                      "addon only exposes in.refresh and in.act:<action_id>, got in.%s"
                      (in_port_to_string jack.port);
                };
            ])
    | Mod_tool _ ->
        [
          Incompatible_module_port
            {
              cable_id;
              detail = "tool modules are output-only and have no In jacks";
            };
        ]
    | Mod_domain _ ->
        [
          Incompatible_module_port
            {
              cable_id;
              detail = "domain modules are output-only and have no In jacks";
            };
        ]
    | Mod_utility uid -> (
        if is_blank uid then
          []
        else
          match Hashtbl.find_opt util_tbl uid with
          | None -> [ Undeclared_utility { cable_id; utility_id = uid } ]
          | Some (`Join slots) -> (
              match jack.port with
              | In_utility_slot slot ->
                  if is_blank slot then
                    [
                      Empty_port_identifier
                        { cable_id; detail = "utility join slot name" };
                    ]
                  else if List.exists (String.equal slot) slots then
                    []
                  else
                    [
                      Undeclared_join_slot { cable_id; utility_id = uid; slot };
                    ]
              | In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
              | In_group_broadcast | In_group_quorum _ | In_addon_refresh
              | In_addon_act _ | In_utility_trigger ->
                  [
                    Incompatible_module_port
                      {
                        cable_id;
                        detail =
                          Printf.sprintf
                            "join utility '%s' only exposes in.slot:<name>, got in.%s"
                            uid (in_port_to_string jack.port);
                      };
                  ])
          | Some (`Gate _) | Some (`Switch _) -> (
              match jack.port with
              | In_utility_trigger -> []
              | In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
              | In_group_broadcast | In_group_quorum _ | In_addon_refresh
              | In_addon_act _ | In_utility_slot _ ->
                  [
                    Incompatible_module_port
                      {
                        cable_id;
                        detail =
                          Printf.sprintf
                            "gate/switch utility '%s' only exposes in.trigger, got in.%s"
                            uid (in_port_to_string jack.port);
                      };
                  ]))
  in
  addr_errs @ port_errs

let validate_payload_refs (cable : cable) =
  let produced = produced_ref_kinds cable.from_jack.port in
  let required_from_port = required_ref_kinds cable.to_jack.port in
  let required_from_filter =
    match cable.filter with
    | Filter_has_ref kind -> [ kind ]
    | Filter_goal_id _ -> [ Goal_ref ]
    | Filter_any | Filter_verdict _ | Filter_tool_name _ -> []
  in
  let required = required_from_port @ required_from_filter in
  List.filter_map
    (fun req ->
      if List.exists (equal_payload_ref_kind req) produced then
        None
      else
        Some
          (Incompatible_payload_ref
             { cable_id = cable.id; required = req; produced }))
    required

let validate_tool_filter (cable : cable) =
  match (cable.from_jack.owner, cable.filter) with
  | Mod_tool source_tool, Filter_tool_name filter_tool ->
      if
        (not (is_blank source_tool))
        && not (String.equal source_tool filter_tool)
      then
        [
          Conflicting_tool_filter
            { cable_id = cable.id; source_tool; filter_tool };
        ]
      else
        []
  | ( Mod_tool _,
      (Filter_any | Filter_verdict _ | Filter_goal_id _ | Filter_has_ref _) )
  | ( ( Mod_keeper _ | Mod_group _ | Mod_addon _ | Mod_domain _ | Mod_utility _
      ),
      ( Filter_any | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _
      | Filter_has_ref _ ) ) ->
      []

let validate_graph ~utilities ~cables =
  let errors = ref [] in
  let add_errs es = errors := List.rev_append es !errors in
  let util_tbl : (string, utility_spec) Hashtbl.t =
    Hashtbl.create (List.length utilities + 1)
  in
  List.iter
    (fun (uid, spec) ->
      if is_blank uid then
        add_errs [ Empty_utility_id ]
      else if Hashtbl.mem util_tbl uid then
        add_errs [ Duplicate_utility_id uid ]
      else (
        Hashtbl.replace util_tbl uid spec;
        match spec with
        | `Join slots -> (
            match check_unique_non_blank slots with
            | Ok () -> ()
            | Error reason ->
                add_errs [ Invalid_join_slots { utility_id = uid; reason } ])
        | `Gate _ -> ()
        | `Switch branches -> (
            let names = List.map fst branches in
            match check_unique_non_blank names with
            | Ok () -> ()
            | Error reason ->
                add_errs
                  [ Invalid_switch_branches { utility_id = uid; reason } ])))
    utilities;
  let seen_cables : (string, unit) Hashtbl.t =
    Hashtbl.create (List.length cables + 1)
  in
  List.iter
    (fun (cable : cable) ->
      if is_blank cable.id then
        add_errs [ Empty_cable_id ]
      else if Hashtbl.mem seen_cables cable.id then
        add_errs [ Duplicate_cable_id cable.id ]
      else
        Hashtbl.replace seen_cables cable.id ();
      add_errs (validate_out_jack ~cable_id:cable.id ~util_tbl cable.from_jack);
      add_errs (validate_in_jack ~cable_id:cable.id ~util_tbl cable.to_jack);
      add_errs (validate_payload_refs cable);
      add_errs (validate_tool_filter cable))
    cables;
  let nodes, adj = build_union_graph [ ("", utilities, cables) ] in
  let cycle_errs =
    find_turnless_sccs ~nodes ~adj
    |> List.map (fun s ->
           let has_addon =
             List.exists
               (function Union_addon _ -> true | Union_utility _ -> false)
               s.witness
           in
           let labels =
             List.map
               (single_patch_node_label ~with_utility_prefix:has_addon)
               s.witness
           in
           if has_addon then
             Turnless_addon_cycle labels
           else
             Combinational_utility_cycle labels)
  in
  add_errs cycle_errs;
  match List.rev !errors with
  | [] -> Ok ()
  | errs -> Error errs
