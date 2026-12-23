
type phase =
| Offline
| Running
| Draining
| Paused
| Stopped
| Crashed
| Restarting

val all_phases : phase list

val phase_eqb : phase -> phase -> bool

val is_terminal : phase -> bool

val can_execute_turn : phase -> bool

val can_transition : phase -> phase -> bool

type conditions = { launch_pending : bool; fiber_alive : bool;
                    operator_paused : bool; stop_requested : bool;
                    restart_requested : bool; drain_complete : bool }

val default_conditions : conditions

val derive_phase : conditions -> phase

type event =
| Operator_pause
| Operator_resume
| Stop_requested
| Drain_complete
| Fiber_started
| Fiber_terminated
| Supervisor_restart_attempt
| Operator_clear_requested

val update_conditions : conditions -> event -> conditions

type entry_event_kind =
| Lifecycle_draining
| Lifecycle_stopped
| Lifecycle_paused
| Lifecycle_restarting
| Lifecycle_restarted
| Lifecycle_resumed

type entry_detail_kind =
| Detail_empty
| Detail_drain_complete
| Detail_operator_request
| Detail_supervisor_restart_requested
| Detail_fiber_launched
| Detail_fiber_recovered
| Detail_event_name

val entry_actions_for :
  phase -> phase -> event -> (entry_event_kind * entry_detail_kind) list

type transition_step = { prev_phase : phase; new_phase : phase;
                         updated_conditions : conditions;
                         entry_actions : (entry_event_kind * entry_detail_kind)
                                         list }

type transition_error =
| Terminal_state_err of phase
| Invalid_transition_err of phase * phase

type transition_outcome =
| Ok_tr of transition_step
| Err_tr of transition_error

val apply_event : phase -> conditions -> event -> transition_outcome

type 'p turn_plan =
| Supervisor_stopped
| Registry_phase_missing
| Phase_not_executable of 'p
| Phase_executable of 'p

val plan_turn :
  ('a2 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a2) -> (unit -> 'a1 option) ->
  'a2 turn_plan

module Advice :
 sig
  type activity =
  | In_progress
  | Waiting_empty
  | Waiting_queued of bool
  | Not_running

  type blocker =
  | Effect
  | Setup
  | Operator

  type response =
  | Inspect_effect
  | Inspect_setup
  | Inspect_operator_action
  | Inspect_stop
  | Inspect_idle
  | Inspect_stall
  | Inspect_mismatch
  | No_response

  val assess : phase -> activity -> response

  val recommend :
    phase option -> activity -> bool -> bool -> blocker option -> response
 end
