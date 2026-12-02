(* Keeper_state_machine_types — phase, conditions, event, entry_action,
   transition types, can_transition matrix, and can_execute_turn.
   Pure default conditions, transition matrix, and work-capable predicates are
   proved in proofs/keeper_state_machine/KeeperStateMachineLaws.v and extracted
   to Keeper_state_machine_laws. *)

module Laws = Keeper_state_machine_laws

type phase = Keeper_state_machine_phase.phase =
  | Offline
  | Running
  | Failing
  | Draining
  | Paused
  | Stopped
  | Crashed
  | Restarting

let phase_to_string = Keeper_state_machine_phase.phase_to_string
let phase_of_string = Keeper_state_machine_phase.phase_of_string
let all_phases = Keeper_state_machine_phase.all_phases

let phase_to_laws : phase -> Laws.phase = function
  | Offline -> Laws.Offline
  | Running -> Laws.Running
  | Failing -> Laws.Failing
  | Draining -> Laws.Draining
  | Paused -> Laws.Paused
  | Stopped -> Laws.Stopped
  | Crashed -> Laws.Crashed
  | Restarting -> Laws.Restarting
;;

(* ── Conditions ────────────────────────────────────────── *)

type conditions =
  { launch_pending : bool
  ; fiber_alive : bool
  ; heartbeat_healthy : bool
  ; turn_healthy : bool
  ; context_handoff_needed : bool
  ; operator_paused : bool
  ; stop_requested : bool
  ; restart_requested : bool
  ; drain_complete : bool
  }

let conditions_of_laws (c : Laws.conditions) : conditions =
  { launch_pending = c.Laws.launch_pending
  ; fiber_alive = c.Laws.fiber_alive
  ; heartbeat_healthy = c.Laws.heartbeat_healthy
  ; turn_healthy = c.Laws.turn_healthy
  ; context_handoff_needed = c.Laws.context_handoff_needed
  ; operator_paused = c.Laws.operator_paused
  ; stop_requested = c.Laws.stop_requested
  ; restart_requested = c.Laws.restart_requested
  ; drain_complete = c.Laws.drain_complete
  }
;;

let default_conditions = conditions_of_laws Laws.default_conditions

(* ── Events ────────────────────────────────────────────── *)

type context_actions = { handoff : bool }

type event =
  | Heartbeat_ok
  | Heartbeat_failed of
      { consecutive : int }
  | Turn_succeeded
  | Turn_failed of
      { consecutive : int }
  | Context_measured of
      { context_ratio : float
      ; message_count : int
      ; token_count : int
      ; context_actions : context_actions
      }
  | Operator_pause
  | Operator_resume
  | Stop_requested
  | Drain_complete
  | Fiber_started
  | Fiber_terminated of { outcome : string }
  | Supervisor_restart_attempt of { attempt : int }
  | Operator_clear_requested of
      { preserve_system : bool
      ; reason : string
      }

let event_to_string = function
  | Heartbeat_ok -> "heartbeat_ok"
  | Heartbeat_failed r -> Printf.sprintf "heartbeat_failed(%d)" r.consecutive
  | Turn_succeeded -> "turn_succeeded"
  | Turn_failed r -> Printf.sprintf "turn_failed(%d)" r.consecutive
  | Context_measured r -> Printf.sprintf "context_measured(ratio=%.3f)" r.context_ratio
  | Operator_pause -> "operator_pause"
  | Operator_resume -> "operator_resume"
  | Stop_requested -> "stop_requested"
  | Drain_complete -> "drain_complete"
  | Fiber_started -> "fiber_started"
  | Fiber_terminated { outcome } -> Printf.sprintf "fiber_terminated(%s)" outcome
  | Supervisor_restart_attempt r ->
    Printf.sprintf "supervisor_restart_attempt(%d)" r.attempt
  | Operator_clear_requested r ->
    Printf.sprintf
      "operator_clear_requested(preserve_system=%b,reason=%s)"
      r.preserve_system
      r.reason
;;

(* ── Entry Actions ─────────────────────────────────────── *)

(** Runtime contract mirrors [.mli]: the registry executes
    [Log_lifecycle] as an observability side effect. *)
type entry_action =
  | Log_lifecycle of
      { event_name : string
      ; detail : string
      }

(* ── Transition Types ──────────────────────────────────── *)

type transition_result =
  { prev_phase : phase
  ; new_phase : phase
  ; updated_conditions : conditions
  ; entry_actions : entry_action list
  ; timestamp : float
  }

type transition_error =
  | Terminal_state of
      { current : phase
      ; attempted_event : string
      }
  | Invalid_transition of
      { from_phase : phase
      ; to_phase : phase
      ; reason : string
      }
  | Precondition_violation of
      { event : string
      ; reason : string
      }

let transition_error_to_string = function
  | Terminal_state r ->
    Printf.sprintf
      "terminal_state: %s cannot accept %s"
      (phase_to_string r.current)
      r.attempted_event
  | Invalid_transition r ->
    Printf.sprintf
      "invalid_transition: %s -> %s (%s)"
      (phase_to_string r.from_phase)
      (phase_to_string r.to_phase)
      r.reason
  | Precondition_violation r ->
    Printf.sprintf "precondition_violation: %s — %s" r.event r.reason
;;

(* ── Transition Matrix ─────────────────────────────────── *)

(* Transition matrix and work-capable predicates are proved in
   proofs/keeper_state_machine/KeeperStateMachineLaws.v and delegated directly
   to Keeper_state_machine_laws. Adding a new variant to [phase] fails
   exhaustiveness in [phase_to_laws] above. *)
let can_transition ~from_phase ~to_phase =
  Laws.can_transition (phase_to_laws from_phase) (phase_to_laws to_phase)
;;

let can_execute_turn phase = Laws.can_execute_turn (phase_to_laws phase)
