type phase =
  Keeper_state_machine_phase.phase =
    Offline
  | Running
  | Draining
  | Paused
  | Stopped
  | Crashed
  | Restarting
val phase_to_string : Keeper_state_machine_phase.phase -> string
val phase_of_string :
  string -> Keeper_state_machine_phase.phase option
val all_phases : Keeper_state_machine_phase.phase list
type conditions = Keeper_state_machine_laws.conditions = {
  launch_pending : bool;
  fiber_alive : bool;
  operator_paused : bool;
  stop_requested : bool;
  restart_requested : bool;
  drain_complete : bool;
}
val default_conditions : conditions
type event =
    Operator_pause
  | Operator_resume
  | Stop_requested
  | Drain_complete
  | Fiber_started
  | Fiber_terminated of { outcome : string; }
  | Supervisor_restart_attempt of { attempt : int; }
  | Operator_clear_requested of { preserve_system : bool; reason : string; }
val event_to_string : event -> string
type entry_action =
    Log_lifecycle of { event_name : string; detail : string; }
type transition_result = {
  prev_phase : phase;
  new_phase : phase;
  updated_conditions : conditions;
  entry_actions : entry_action list;
  timestamp : float;
}
type transition_error =
    Terminal_state of { current : phase; attempted_event : string; }
  | Invalid_transition of { from_phase : phase; to_phase : phase;
      reason : string;
    }
  | Precondition_violation of { event : string; reason : string; }
val transition_error_to_string : transition_error -> string
val can_transition : from_phase:phase -> to_phase:phase -> bool
val can_execute_turn : phase -> bool
