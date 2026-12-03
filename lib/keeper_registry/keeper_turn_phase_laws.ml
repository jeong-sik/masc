
type turn_phase =
| Tp_idle
| Tp_prompting
| Tp_routing
| Tp_executing
| Tp_finalizing
| Tp_exhausted

type turn_phase_edge =
| Edge_idle_to_prompting
| Edge_prompting_to_routing
| Edge_prompting_to_executing
| Edge_prompting_to_finalizing
| Edge_prompting_to_exhausted
| Edge_routing_to_prompting
| Edge_routing_to_executing
| Edge_routing_to_exhausted
| Edge_executing_to_prompting
| Edge_executing_to_routing
| Edge_executing_to_finalizing
| Edge_executing_to_exhausted
| Edge_finalizing_to_prompting
| Edge_finalizing_to_routing
| Edge_finalizing_to_executing
| Edge_finalizing_to_exhausted
| Edge_exhausted_to_prompting
| Edge_exhausted_to_routing
| Edge_exhausted_to_executing

type turn_phase_violation =
| Viol_idle_to_routing
| Viol_idle_to_executing
| Viol_idle_to_finalizing
| Viol_idle_to_exhausted
| Viol_prompting_to_idle
| Viol_routing_to_idle
| Viol_routing_to_finalizing
| Viol_executing_to_idle
| Viol_finalizing_to_idle
| Viol_exhausted_to_idle
| Viol_exhausted_to_finalizing

type turn_phase_resolve_outcome =
| Out_transition of turn_phase_edge
| Out_idempotent
| Out_violation of turn_phase_violation

type decision_stage =
| Ds_undecided
| Ds_guard_ok
| Ds_tool_policy_selected

type decision_stage_active =
| Da_guard_ok
| Da_tool_policy_selected

(** val all_turn_phases : turn_phase list **)

let all_turn_phases =
  Tp_idle :: (Tp_prompting :: (Tp_routing :: (Tp_executing :: (Tp_finalizing :: (Tp_exhausted :: [])))))

(** val is_turn_idle : turn_phase -> bool **)

let is_turn_idle = function
| Tp_idle -> true
| Tp_prompting -> false
| Tp_routing -> false
| Tp_executing -> false
| Tp_finalizing -> false
| Tp_exhausted -> false

(** val is_turn_active : turn_phase -> bool **)

let is_turn_active = function
| Tp_idle -> false
| Tp_prompting -> true
| Tp_routing -> true
| Tp_executing -> true
| Tp_finalizing -> true
| Tp_exhausted -> false

(** val is_turn_terminal : turn_phase -> bool **)

let is_turn_terminal = function
| Tp_idle -> false
| Tp_prompting -> false
| Tp_routing -> false
| Tp_executing -> false
| Tp_finalizing -> false
| Tp_exhausted -> true

(** val resolve_turn_phase_transition :
    turn_phase -> turn_phase -> turn_phase_resolve_outcome **)

let resolve_turn_phase_transition src dst =
  match src with
  | Tp_idle ->
    (match dst with
     | Tp_idle -> Out_idempotent
     | Tp_prompting -> Out_transition Edge_idle_to_prompting
     | Tp_routing -> Out_violation Viol_idle_to_routing
     | Tp_executing -> Out_violation Viol_idle_to_executing
     | Tp_finalizing -> Out_violation Viol_idle_to_finalizing
     | Tp_exhausted -> Out_violation Viol_idle_to_exhausted)
  | Tp_prompting ->
    (match dst with
     | Tp_idle -> Out_violation Viol_prompting_to_idle
     | Tp_prompting -> Out_idempotent
     | Tp_routing -> Out_transition Edge_prompting_to_routing
     | Tp_executing -> Out_transition Edge_prompting_to_executing
     | Tp_finalizing -> Out_transition Edge_prompting_to_finalizing
     | Tp_exhausted -> Out_transition Edge_prompting_to_exhausted)
  | Tp_routing ->
    (match dst with
     | Tp_idle -> Out_violation Viol_routing_to_idle
     | Tp_prompting -> Out_transition Edge_routing_to_prompting
     | Tp_routing -> Out_idempotent
     | Tp_executing -> Out_transition Edge_routing_to_executing
     | Tp_finalizing -> Out_violation Viol_routing_to_finalizing
     | Tp_exhausted -> Out_transition Edge_routing_to_exhausted)
  | Tp_executing ->
    (match dst with
     | Tp_idle -> Out_violation Viol_executing_to_idle
     | Tp_prompting -> Out_transition Edge_executing_to_prompting
     | Tp_routing -> Out_transition Edge_executing_to_routing
     | Tp_executing -> Out_idempotent
     | Tp_finalizing -> Out_transition Edge_executing_to_finalizing
     | Tp_exhausted -> Out_transition Edge_executing_to_exhausted)
  | Tp_finalizing ->
    (match dst with
     | Tp_idle -> Out_violation Viol_finalizing_to_idle
     | Tp_prompting -> Out_transition Edge_finalizing_to_prompting
     | Tp_routing -> Out_transition Edge_finalizing_to_routing
     | Tp_executing -> Out_transition Edge_finalizing_to_executing
     | Tp_finalizing -> Out_idempotent
     | Tp_exhausted -> Out_transition Edge_finalizing_to_exhausted)
  | Tp_exhausted ->
    (match dst with
     | Tp_idle -> Out_violation Viol_exhausted_to_idle
     | Tp_prompting -> Out_transition Edge_exhausted_to_prompting
     | Tp_routing -> Out_transition Edge_exhausted_to_routing
     | Tp_executing -> Out_transition Edge_exhausted_to_executing
     | Tp_finalizing -> Out_violation Viol_exhausted_to_finalizing
     | Tp_exhausted -> Out_idempotent)

(** val all_decision_stages : decision_stage list **)

let all_decision_stages =
  Ds_undecided :: (Ds_guard_ok :: (Ds_tool_policy_selected :: []))

(** val is_decision_idle : decision_stage -> bool **)

let is_decision_idle = function
| Ds_undecided -> true
| Ds_guard_ok -> false
| Ds_tool_policy_selected -> false

(** val is_decision_active : decision_stage -> bool **)

let is_decision_active = function
| Ds_undecided -> false
| Ds_guard_ok -> true
| Ds_tool_policy_selected -> true

(** val is_decision_terminal : decision_stage -> bool **)

let is_decision_terminal = function
| Ds_undecided -> false
| Ds_guard_ok -> false
| Ds_tool_policy_selected -> false

(** val decision_active_to_stage : decision_stage_active -> decision_stage **)

let decision_active_to_stage = function
| Da_guard_ok -> Ds_guard_ok
| Da_tool_policy_selected -> Ds_tool_policy_selected
