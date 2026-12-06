(** Turn-phase FSM types and transitions. *)

exception Keeper_fiber_crash

type turn_phase =
  | Turn_idle
  | Turn_prompting
  | Turn_routing
  | Turn_executing
  | Turn_finalizing
  | Turn_exhausted

val to_tla_symbol : turn_phase -> string
val all_symbols : string list
val all_states : turn_phase list
val terminal_symbols : string list
val active_symbols : string list
val idle_symbols : string list
val is_terminal : turn_phase -> bool
val is_active : turn_phase -> bool
val is_idle : turn_phase -> bool

type turn_idle
type turn_prompting
type turn_routing
type turn_executing
type turn_finalizing
type turn_exhausted

type 'a turn_phase_witness =
  | Turn_idle : turn_idle turn_phase_witness
  | Turn_prompting : turn_prompting turn_phase_witness
  | Turn_routing : turn_routing turn_phase_witness
  | Turn_executing : turn_executing turn_phase_witness
  | Turn_finalizing : turn_finalizing turn_phase_witness
  | Turn_exhausted : turn_exhausted turn_phase_witness

type packed_turn_phase = Packed : 'a turn_phase_witness -> packed_turn_phase

val packed_turn_phase_label : packed_turn_phase -> string

module Turn_phase_transition : sig
  type ('from, 'to_) t =
    | Idle_to_prompting : (turn_idle, turn_prompting) t
    | Prompting_to_routing : (turn_prompting, turn_routing) t
    | Prompting_to_executing : (turn_prompting, turn_executing) t
    | Prompting_to_finalizing : (turn_prompting, turn_finalizing) t
    | Prompting_to_exhausted : (turn_prompting, turn_exhausted) t
    | Routing_to_prompting : (turn_routing, turn_prompting) t
    | Routing_to_executing : (turn_routing, turn_executing) t
    | Routing_to_exhausted : (turn_routing, turn_exhausted) t
    | Executing_to_prompting : (turn_executing, turn_prompting) t
    | Executing_to_routing : (turn_executing, turn_routing) t
    | Executing_to_finalizing : (turn_executing, turn_finalizing) t
    | Executing_to_exhausted : (turn_executing, turn_exhausted) t
    | Finalizing_to_prompting : (turn_finalizing, turn_prompting) t
    | Finalizing_to_routing : (turn_finalizing, turn_routing) t
    | Finalizing_to_executing : (turn_finalizing, turn_executing) t
    | Finalizing_to_exhausted : (turn_finalizing, turn_exhausted) t
    | Exhausted_to_prompting : (turn_exhausted, turn_prompting) t
    | Exhausted_to_routing : (turn_exhausted, turn_routing) t
    | Exhausted_to_executing : (turn_exhausted, turn_executing) t

  type packed = Packed_transition : ('a, 'b) t -> packed

  val to_tag : ('from, 'to_) t -> string
end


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

val turn_phase_transition_spec_violation_to_tag
  : turn_phase_transition_spec_violation -> string

exception Turn_phase_transition_violation of
  { where : string
  ; from : packed_turn_phase
  ; to_ : packed_turn_phase
  ; violation : turn_phase_transition_spec_violation
  }

val raise_turn_phase_transition_violation
  : where:string
  -> from:packed_turn_phase
  -> to_:packed_turn_phase
  -> violation:turn_phase_transition_spec_violation
  -> 'a

type turn_phase_resolve_outcome =
  | Resolved_turn_transition of Turn_phase_transition.packed
  | Resolved_turn_idempotent
  | Resolved_turn_violation of turn_phase_transition_spec_violation

val resolve_turn_phase_transition
  : from:packed_turn_phase -> target:packed_turn_phase -> turn_phase_resolve_outcome
