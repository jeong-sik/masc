(** Keeper_registry_types_turn_phase — turn_phase FSM types and transitions.

    Extracted from [Keeper_registry_types] (996 LoC). Pure type definitions
    and functions for the turn_phase GADT, witnesses, transition matrix,
    spec violation types, and resolver.

    @since Keeper 500-line decomposition *)

(** Pure control-flow signal for immediate fiber termination.
    Carries no state — failure reason must be pre-stored via
    [set_failure_reason] before raising. *)
exception Keeper_fiber_crash
type turn_phase =
  | Turn_idle
  | Turn_prompting
  | Turn_routing
  | Turn_executing
  | Turn_finalizing
  | Turn_exhausted

let to_tla_symbol = function
  | Turn_idle -> "turn_idle"
  | Turn_prompting -> "turn_prompting"
  | Turn_routing -> "turn_routing"
  | Turn_executing -> "turn_executing"
  | Turn_finalizing -> "turn_finalizing"
  | Turn_exhausted -> "turn_exhausted"
;;

module Laws = Keeper_turn_phase_laws

let phase_to_laws = function
  | Turn_idle -> Laws.Tp_idle
  | Turn_prompting -> Laws.Tp_prompting
  | Turn_routing -> Laws.Tp_routing
  | Turn_executing -> Laws.Tp_executing
  | Turn_finalizing -> Laws.Tp_finalizing
  | Turn_exhausted -> Laws.Tp_exhausted
;;

let phase_of_laws = function
  | Laws.Tp_idle -> Turn_idle
  | Laws.Tp_prompting -> Turn_prompting
  | Laws.Tp_routing -> Turn_routing
  | Laws.Tp_executing -> Turn_executing
  | Laws.Tp_finalizing -> Turn_finalizing
  | Laws.Tp_exhausted -> Turn_exhausted
;;

let all_states = List.map phase_of_laws Laws.all_turn_phases
let is_idle phase = Laws.is_turn_idle (phase_to_laws phase)
let is_active phase = Laws.is_turn_active (phase_to_laws phase)
let is_terminal phase = Laws.is_turn_terminal (phase_to_laws phase)

let all_symbols = List.map to_tla_symbol all_states

let terminal_symbols =
  List.filter_map
    (fun phase -> if is_terminal phase then Some (to_tla_symbol phase) else None)
    all_states
;;

let active_symbols =
  List.filter_map
    (fun phase -> if is_active phase then Some (to_tla_symbol phase) else None)
    all_states
;;

let idle_symbols =
  List.filter_map
    (fun phase -> if is_idle phase then Some (to_tla_symbol phase) else None)
    all_states
;;

(* Verify once at module load that [phase_to_laws] / [phase_of_laws] form a
   two-way bijection and that [Keeper_turn_phase_laws] partitions every
   [turn_phase] into exactly one idle/active/terminal class with distinct
   symbols. *)
let () =
  assert (List.length (List.sort_uniq String.compare all_symbols) = List.length all_states);
  assert (
    List.length idle_symbols
    + List.length active_symbols
    + List.length terminal_symbols
    = List.length all_symbols);
  List.iter
    (fun phase ->
      assert (phase_of_laws (phase_to_laws phase) = phase);
      let count =
        (if is_idle phase then 1 else 0)
        + (if is_active phase then 1 else 0)
        + (if is_terminal phase then 1 else 0)
      in
      assert (count = 1))
    all_states;
  List.iter
    (fun lphase -> assert (phase_to_laws (phase_of_laws lphase) = lphase))
    Laws.all_turn_phases
;;

(* Phantom witness types for turn_phase GADT (Tier B5 pattern).
   Covers all 6 phases of [turn_phase], keeping the transition matrix below
   compile-time exhaustive. *)
type turn_idle = |
type turn_prompting = |
type turn_routing = |
type turn_executing = |
type turn_finalizing = |
type turn_exhausted = |

type 'a turn_phase_witness =
  | Turn_idle : turn_idle turn_phase_witness
  | Turn_prompting : turn_prompting turn_phase_witness
  | Turn_routing : turn_routing turn_phase_witness
  | Turn_executing : turn_executing turn_phase_witness
  | Turn_finalizing : turn_finalizing turn_phase_witness
  | Turn_exhausted : turn_exhausted turn_phase_witness

type packed_turn_phase = Packed : 'a turn_phase_witness -> packed_turn_phase

let packed_to_laws : packed_turn_phase -> Laws.turn_phase = function
  | Packed Turn_idle -> Laws.Tp_idle
  | Packed Turn_prompting -> Laws.Tp_prompting
  | Packed Turn_routing -> Laws.Tp_routing
  | Packed Turn_executing -> Laws.Tp_executing
  | Packed Turn_finalizing -> Laws.Tp_finalizing
  | Packed Turn_exhausted -> Laws.Tp_exhausted
;;

(* Diagnostic label for invalid-transition error messages.  Must stay in
   sync with the [turn_phase] variant — adding a constructor will fail
   compilation here, which forces the operator to extend
   [resolve_turn_phase_transition] at the same time. *)
let packed_turn_phase_label : packed_turn_phase -> string = function
  | Packed Turn_idle -> "Turn_idle"
  | Packed Turn_prompting -> "Turn_prompting"
  | Packed Turn_routing -> "Turn_routing"
  | Packed Turn_executing -> "Turn_executing"
  | Packed Turn_finalizing -> "Turn_finalizing"
  | Packed Turn_exhausted -> "Turn_exhausted"
;;

(* GADT-encoded turn_phase transitions.  Idempotent
   self-loops are NOT represented (they are mutator-boundary no-ops; the
   resolver returns [Resolved_turn_idempotent] for them).  This module
   enumerates the 19 valid cross-state transitions of the 6-variant
   [turn_phase] FSM.  The 11
   forbidden pairs have no constructor and are therefore
   type-unrepresentable.  Adding a new [turn_phase] variant will trigger
   Warning 8 in [to_tag] and in [Keeper_turn_phase_laws] boundary converters. *)
module Turn_phase_transition = struct
  type ('from, 'to_) t =
    (* Boot dispatch (1). *)
    | Idle_to_prompting : (turn_idle, turn_prompting) t
    (* From Prompting (4): routing / executing / finalizing / exhausted. *)
    | Prompting_to_routing : (turn_prompting, turn_routing) t
    | Prompting_to_executing : (turn_prompting, turn_executing) t
    | Prompting_to_finalizing : (turn_prompting, turn_finalizing) t
    | Prompting_to_exhausted : (turn_prompting, turn_exhausted) t
    (* From Routing (3): retry-back / dispatch / exhausted. *)
    | Routing_to_prompting : (turn_routing, turn_prompting) t
    | Routing_to_executing : (turn_routing, turn_executing) t
    | Routing_to_exhausted : (turn_routing, turn_exhausted) t
    (* From Executing (4): retry-back / re-entry / completion / exhausted. *)
    | Executing_to_prompting : (turn_executing, turn_prompting) t
    | Executing_to_routing : (turn_executing, turn_routing) t
    | Executing_to_finalizing : (turn_executing, turn_finalizing) t
    | Executing_to_exhausted : (turn_executing, turn_exhausted) t
    (* From Finalizing (4): degraded retry across phases. *)
    | Finalizing_to_prompting : (turn_finalizing, turn_prompting) t
    | Finalizing_to_routing : (turn_finalizing, turn_routing) t
    | Finalizing_to_executing : (turn_finalizing, turn_executing) t
    | Finalizing_to_exhausted : (turn_finalizing, turn_exhausted) t
    (* From Exhausted (3). Declared legal and resolved by
       [resolve_turn_phase_transition], but no site in this tree drives a turn
       out of Exhausted, so the three are reachable only through that table.
       Census candidate. *)
    | Exhausted_to_prompting : (turn_exhausted, turn_prompting) t
    | Exhausted_to_routing : (turn_exhausted, turn_routing) t
    | Exhausted_to_executing : (turn_exhausted, turn_executing) t

  type packed = Packed_transition : ('a, 'b) t -> packed

  let to_tag : type a b. (a, b) t -> string = function
    | Idle_to_prompting -> "idle->prompting"
    | Prompting_to_routing -> "prompting->routing"
    | Prompting_to_executing -> "prompting->executing"
    | Prompting_to_finalizing -> "prompting->finalizing"
    | Prompting_to_exhausted -> "prompting->exhausted"
    | Routing_to_prompting -> "routing->prompting"
    | Routing_to_executing -> "routing->executing"
    | Routing_to_exhausted -> "routing->exhausted"
    | Executing_to_prompting -> "executing->prompting"
    | Executing_to_routing -> "executing->routing"
    | Executing_to_finalizing -> "executing->finalizing"
    | Executing_to_exhausted -> "executing->exhausted"
    | Finalizing_to_prompting -> "finalizing->prompting"
    | Finalizing_to_routing -> "finalizing->routing"
    | Finalizing_to_executing -> "finalizing->executing"
    | Finalizing_to_exhausted -> "finalizing->exhausted"
    | Exhausted_to_prompting -> "exhausted->prompting"
    | Exhausted_to_routing -> "exhausted->routing"
    | Exhausted_to_executing -> "exhausted->executing"
  ;;
end

(* Typed error for turn_phase transition spec violations.
   Each of the 11 forbidden pairs has its own constructor. *)
type turn_phase_transition_spec_violation =
  | Idle_to_routing
  | Idle_to_executing
  | Idle_to_finalizing
  | Idle_to_exhausted
  | Prompting_to_idle
  | Routing_to_idle
  | Routing_to_finalizing
  | Executing_to_idle
  | Finalizing_to_idle
  | Exhausted_to_idle
  | Exhausted_to_finalizing

let turn_phase_transition_spec_violation_to_tag = function
  | Idle_to_routing -> "idle->routing"
  | Idle_to_executing -> "idle->executing"
  | Idle_to_finalizing -> "idle->finalizing"
  | Idle_to_exhausted -> "idle->exhausted"
  | Prompting_to_idle -> "prompting->idle"
  | Routing_to_idle -> "routing->idle"
  | Routing_to_finalizing -> "routing->finalizing"
  | Executing_to_idle -> "executing->idle"
  | Finalizing_to_idle -> "finalizing->idle"
  | Exhausted_to_idle -> "exhausted->idle"
  | Exhausted_to_finalizing -> "exhausted->finalizing"
;;

(* Typed exception for forbidden turn_phase transitions.
   The typed [turn_phase_transition_spec_violation] payload travels on the
   exception instead of through a string message. Raised by
   [set_turn_phase] / [set_turn_phase_direct]. The registered
   [Printexc] printer reproduces the original message for generic catchers
   and log output. *)
exception
  Turn_phase_transition_violation of
    { where : string
    ; from : packed_turn_phase
    ; to_ : packed_turn_phase
    ; violation : turn_phase_transition_spec_violation
    }

let turn_phase_transition_violation_message ~where ~from ~to_ ~violation =
  Printf.sprintf
    "%s: invalid turn_phase transition %s -> %s (spec_violation=%s)"
    where
    (packed_turn_phase_label from)
    (packed_turn_phase_label to_)
    (turn_phase_transition_spec_violation_to_tag violation)
;;

let raise_turn_phase_transition_violation ~where ~from ~to_ ~violation =
  raise (Turn_phase_transition_violation { where; from; to_; violation })
;;

let () =
  Printexc.register_printer (function
    | Turn_phase_transition_violation { where; from; to_; violation } ->
      Some (turn_phase_transition_violation_message ~where ~from ~to_ ~violation)
    | _ -> None)
;;

(* Resolver for turn_phase transitions, delegated to the Rocq-proved 6x6 matrix
   in [proofs/turn_phase/TurnPhaseLaws.v] via [Keeper_turn_phase_laws]. *)
type turn_phase_resolve_outcome =
  | Resolved_turn_transition of Turn_phase_transition.packed
  | Resolved_turn_idempotent
  | Resolved_turn_violation of turn_phase_transition_spec_violation

let edge_to_packed : Laws.turn_phase_edge -> Turn_phase_transition.packed = function
  | Laws.Edge_idle_to_prompting ->
    Turn_phase_transition.Packed_transition Idle_to_prompting
  | Laws.Edge_prompting_to_routing ->
    Turn_phase_transition.Packed_transition Prompting_to_routing
  | Laws.Edge_prompting_to_executing ->
    Turn_phase_transition.Packed_transition Prompting_to_executing
  | Laws.Edge_prompting_to_finalizing ->
    Turn_phase_transition.Packed_transition Prompting_to_finalizing
  | Laws.Edge_prompting_to_exhausted ->
    Turn_phase_transition.Packed_transition Prompting_to_exhausted
  | Laws.Edge_routing_to_prompting ->
    Turn_phase_transition.Packed_transition Routing_to_prompting
  | Laws.Edge_routing_to_executing ->
    Turn_phase_transition.Packed_transition Routing_to_executing
  | Laws.Edge_routing_to_exhausted ->
    Turn_phase_transition.Packed_transition Routing_to_exhausted
  | Laws.Edge_executing_to_prompting ->
    Turn_phase_transition.Packed_transition Executing_to_prompting
  | Laws.Edge_executing_to_routing ->
    Turn_phase_transition.Packed_transition Executing_to_routing
  | Laws.Edge_executing_to_finalizing ->
    Turn_phase_transition.Packed_transition Executing_to_finalizing
  | Laws.Edge_executing_to_exhausted ->
    Turn_phase_transition.Packed_transition Executing_to_exhausted
  | Laws.Edge_finalizing_to_prompting ->
    Turn_phase_transition.Packed_transition Finalizing_to_prompting
  | Laws.Edge_finalizing_to_routing ->
    Turn_phase_transition.Packed_transition Finalizing_to_routing
  | Laws.Edge_finalizing_to_executing ->
    Turn_phase_transition.Packed_transition Finalizing_to_executing
  | Laws.Edge_finalizing_to_exhausted ->
    Turn_phase_transition.Packed_transition Finalizing_to_exhausted
  | Laws.Edge_exhausted_to_prompting ->
    Turn_phase_transition.Packed_transition Exhausted_to_prompting
  | Laws.Edge_exhausted_to_routing ->
    Turn_phase_transition.Packed_transition Exhausted_to_routing
  | Laws.Edge_exhausted_to_executing ->
    Turn_phase_transition.Packed_transition Exhausted_to_executing
;;

let violation_of_laws : Laws.turn_phase_violation -> turn_phase_transition_spec_violation =
  function
  | Laws.Viol_idle_to_routing -> Idle_to_routing
  | Laws.Viol_idle_to_executing -> Idle_to_executing
  | Laws.Viol_idle_to_finalizing -> Idle_to_finalizing
  | Laws.Viol_idle_to_exhausted -> Idle_to_exhausted
  | Laws.Viol_prompting_to_idle -> Prompting_to_idle
  | Laws.Viol_routing_to_idle -> Routing_to_idle
  | Laws.Viol_routing_to_finalizing -> Routing_to_finalizing
  | Laws.Viol_executing_to_idle -> Executing_to_idle
  | Laws.Viol_finalizing_to_idle -> Finalizing_to_idle
  | Laws.Viol_exhausted_to_idle -> Exhausted_to_idle
  | Laws.Viol_exhausted_to_finalizing -> Exhausted_to_finalizing
;;

let outcome_of_laws = function
  | Laws.Out_transition edge -> Resolved_turn_transition (edge_to_packed edge)
  | Laws.Out_idempotent -> Resolved_turn_idempotent
  | Laws.Out_violation violation -> Resolved_turn_violation (violation_of_laws violation)
;;

let resolve_turn_phase_transition
      ~(from : packed_turn_phase)
      ~(target : packed_turn_phase)
  : turn_phase_resolve_outcome
  =
  Laws.resolve_turn_phase_transition (packed_to_laws from) (packed_to_laws target)
  |> outcome_of_laws
;;
