(** Keeper_registry_types_decision — decision_stage FSM types and transitions.

    Extracted from [Keeper_registry_types] (658 LoC). Pure type definitions
    and functions for the decision_stage GADT, witnesses, and transition matrix.

    @since Keeper 500-line decomposition *)

type decision_stage =
  | Decision_undecided
  | Decision_guard_ok
  | Decision_tool_policy_selected

let to_tla_symbol = function
  | Decision_undecided -> "decision_undecided"
  | Decision_guard_ok -> "decision_guard_ok"
  | Decision_tool_policy_selected -> "decision_tool_policy_selected"
;;

module Laws = Keeper_turn_phase_laws

let stage_to_laws = function
  | Decision_undecided -> Laws.Ds_undecided
  | Decision_guard_ok -> Laws.Ds_guard_ok
  | Decision_tool_policy_selected -> Laws.Ds_tool_policy_selected
;;

let stage_of_laws = function
  | Laws.Ds_undecided -> Decision_undecided
  | Laws.Ds_guard_ok -> Decision_guard_ok
  | Laws.Ds_tool_policy_selected -> Decision_tool_policy_selected
;;

let all_states = List.map stage_of_laws Laws.all_decision_stages
let is_idle stage = Laws.is_decision_idle (stage_to_laws stage)
let is_active stage = Laws.is_decision_active (stage_to_laws stage)
let is_terminal stage = Laws.is_decision_terminal (stage_to_laws stage)

let all_symbols = List.map to_tla_symbol all_states

let terminal_symbols =
  List.filter_map
    (fun stage -> if is_terminal stage then Some (to_tla_symbol stage) else None)
    all_states
;;

let active_symbols =
  List.filter_map
    (fun stage -> if is_active stage then Some (to_tla_symbol stage) else None)
    all_states
;;

let idle_symbols =
  List.filter_map
    (fun stage -> if is_idle stage then Some (to_tla_symbol stage) else None)
    all_states
;;

(* Verify once at module load that [stage_to_laws] / [stage_of_laws] form a
   two-way bijection and that [Keeper_turn_phase_laws] partitions every
   [decision_stage] into exactly one idle/active/terminal class with distinct
   symbols. *)
let () =
  assert (List.length (List.sort_uniq String.compare all_symbols) = List.length all_states);
  assert (
    List.length idle_symbols
    + List.length active_symbols
    + List.length terminal_symbols
    = List.length all_symbols);
  List.iter
    (fun stage ->
      assert (stage_of_laws (stage_to_laws stage) = stage);
      let count =
        (if is_idle stage then 1 else 0)
        + (if is_active stage then 1 else 0)
        + (if is_terminal stage then 1 else 0)
      in
      assert (count = 1))
    all_states;
  List.iter
    (fun lstage -> assert (stage_to_laws (stage_of_laws lstage) = lstage))
    Laws.all_decision_stages
;;

type decision_undecided = |
type decision_guard_ok = |
type decision_tool_policy_selected = |

type 'a decision_stage_witness =
  | Decision_undecided : decision_undecided decision_stage_witness
  | Decision_guard_ok : decision_guard_ok decision_stage_witness
  | Decision_tool_policy_selected : decision_tool_policy_selected decision_stage_witness

type packed_decision_stage = Packed : 'a decision_stage_witness -> packed_decision_stage

(* Decision stages valid as ADVANCE targets within a turn.
   Excludes [Decision_undecided] (the initial state, set only by
   [mark_turn_started] / [mark_agent_core_turn_started]).  The 2 spec-forbidden
   [<active>_to_undecided] transitions are unrepresentable through this
   type, replacing the prior runtime [invalid_arg] inside
   [set_turn_decision_stage]. *)
type decision_stage_active =
  | Decision_active_tool_policy_selected

let active_to_laws = function
  | Decision_active_tool_policy_selected -> Laws.Da_tool_policy_selected
;;

let stage_to_packed = function
  | Laws.Ds_undecided -> Packed Decision_undecided
  | Laws.Ds_guard_ok -> Packed Decision_guard_ok
  | Laws.Ds_tool_policy_selected -> Packed Decision_tool_policy_selected
;;

let decision_stage_active_to_packed (active : decision_stage_active)
  : packed_decision_stage
  =
  Laws.decision_active_to_stage (active_to_laws active) |> stage_to_packed
;;
