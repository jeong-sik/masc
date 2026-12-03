(** Keeper_registry_types_decision — decision_stage FSM types and transitions.

    Extracted from [Keeper_registry_types] (658 LoC). Pure type definitions
    and functions for the decision_stage GADT, witnesses, and transition matrix.

    @since Keeper 500-line decomposition *)

type decision_stage =
  | Decision_undecided [@tla.idle]
  | Decision_guard_ok [@tla.active]
  | Decision_tool_policy_selected [@tla.active]
[@@deriving tla]

let ppx_all_states = all_states
let ppx_is_idle = is_idle
let ppx_is_active = is_active
let ppx_is_terminal = is_terminal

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

(* Verify once at module load that [ppx_tla]'s generated [all_states] and
   [@tla.idle]/[@tla.active]/[@tla.terminal] predicates match the proved
   [Keeper_turn_phase_laws] classification across every constructor. *)
let () =
  assert (all_states = ppx_all_states);
  List.iter
    (fun stage ->
      assert (stage_of_laws (stage_to_laws stage) = stage);
      assert (Bool.equal (is_idle stage) (ppx_is_idle stage));
      assert (Bool.equal (is_active stage) (ppx_is_active stage));
      assert (Bool.equal (is_terminal stage) (ppx_is_terminal stage)))
    all_states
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
  | Decision_active_guard_ok
  | Decision_active_tool_policy_selected

let active_to_laws = function
  | Decision_active_guard_ok -> Laws.Da_guard_ok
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
