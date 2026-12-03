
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

val all_turn_phases : turn_phase list

val is_turn_idle : turn_phase -> bool

val is_turn_active : turn_phase -> bool

val is_turn_terminal : turn_phase -> bool

val resolve_turn_phase_transition :
  turn_phase -> turn_phase -> turn_phase_resolve_outcome

val all_decision_stages : decision_stage list

val is_decision_idle : decision_stage -> bool

val is_decision_active : decision_stage -> bool

val is_decision_terminal : decision_stage -> bool

val decision_active_to_stage : decision_stage_active -> decision_stage
