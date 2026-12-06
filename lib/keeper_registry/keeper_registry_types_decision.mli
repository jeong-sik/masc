(** Decision-stage FSM types and transitions. *)

type decision_stage =
  | Decision_undecided
  | Decision_guard_ok
  | Decision_tool_policy_selected

val to_tla_symbol : decision_stage -> string
val all_symbols : string list
val all_states : decision_stage list
val terminal_symbols : string list
val active_symbols : string list
val idle_symbols : string list
val is_terminal : decision_stage -> bool
val is_active : decision_stage -> bool
val is_idle : decision_stage -> bool

type decision_undecided
type decision_guard_ok
type decision_tool_policy_selected

type 'a decision_stage_witness =
  | Decision_undecided : decision_undecided decision_stage_witness
  | Decision_guard_ok : decision_guard_ok decision_stage_witness
  | Decision_tool_policy_selected : decision_tool_policy_selected decision_stage_witness

type packed_decision_stage = Packed : 'a decision_stage_witness -> packed_decision_stage

type decision_stage_active =
  | Decision_active_tool_policy_selected

val decision_stage_active_to_packed
  :  decision_stage_active
  -> packed_decision_stage
