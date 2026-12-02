
type phase =
| Offline
| Running
| Failing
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
                    heartbeat_healthy : bool; turn_healthy : bool;
                    context_handoff_needed : bool; operator_paused : 
                    bool; stop_requested : bool; restart_requested : 
                    bool; drain_complete : bool }

val default_conditions : conditions

val derive_phase : conditions -> phase

type event =
| Heartbeat_ok
| Heartbeat_failed
| Turn_succeeded
| Turn_failed
| Context_measured of bool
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
| Lifecycle_failing
| Lifecycle_paused
| Lifecycle_restarting
| Lifecycle_restarted
| Lifecycle_recovered
| Lifecycle_resumed

type entry_detail_kind =
| Detail_empty
| Detail_drain_complete
| Detail_operator_request
| Detail_supervisor_restart_requested
| Detail_fiber_launched
| Detail_failure_counters_reset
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
