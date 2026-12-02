(** Keeper State Machine — Deterministic Core.
    Pure lifecycle phase derivation, condition updates, symbolic entry actions,
    and transition evaluation are proved in
    [proofs/keeper_state_machine/KeeperStateMachineLaws.v] and extracted to
    [Keeper_state_machine_laws]. This module owns total constructor bijections,
    lifecycle string formatting, wall-clock timestamp passthrough, and
    [Attribution.t] envelope rendering. *)

(* ── Phase ─────────────────────────────────────────────── *)

(* Types, transition matrix, and predicates extracted to
   [Keeper_state_machine_types] (godfile decomp). *)
include Keeper_state_machine_types

module Laws = Keeper_state_machine_laws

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

let phase_of_laws : Laws.phase -> phase = function
  | Laws.Offline -> Offline
  | Laws.Running -> Running
  | Laws.Failing -> Failing
  | Laws.Draining -> Draining
  | Laws.Paused -> Paused
  | Laws.Stopped -> Stopped
  | Laws.Crashed -> Crashed
  | Laws.Restarting -> Restarting
;;

let conditions_to_laws (c : conditions) : Laws.conditions =
  { Laws.launch_pending = c.launch_pending
  ; fiber_alive = c.fiber_alive
  ; heartbeat_healthy = c.heartbeat_healthy
  ; turn_healthy = c.turn_healthy
  ; context_handoff_needed = c.context_handoff_needed
  ; operator_paused = c.operator_paused
  ; stop_requested = c.stop_requested
  ; restart_requested = c.restart_requested
  ; drain_complete = c.drain_complete
  }
;;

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

(* Exhaustive mapping with no wildcard catch-all: adding a constructor to
   [event] surfaces a compile error here rather than silently inheriting
   default behavior. Observational payloads are dropped at this boundary so
   [Keeper_state_machine_laws] structurally cannot branch on counts or text. *)
let event_to_laws : event -> Laws.event = function
  | Heartbeat_ok -> Laws.Heartbeat_ok
  | Heartbeat_failed _ -> Laws.Heartbeat_failed
  | Turn_succeeded -> Laws.Turn_succeeded
  | Turn_failed _ -> Laws.Turn_failed
  | Context_measured { context_actions; _ } ->
    Laws.Context_measured context_actions.handoff
  | Operator_pause -> Laws.Operator_pause
  | Operator_resume -> Laws.Operator_resume
  | Stop_requested -> Laws.Stop_requested
  | Drain_complete -> Laws.Drain_complete
  | Fiber_started -> Laws.Fiber_started
  | Fiber_terminated _ -> Laws.Fiber_terminated
  | Supervisor_restart_attempt _ -> Laws.Supervisor_restart_attempt
  | Operator_clear_requested _ -> Laws.Operator_clear_requested
;;

let entry_action_of_laws
      ~(event : event)
      ((kind, detail_kind) : Laws.entry_event_kind * Laws.entry_detail_kind)
  : entry_action
  =
  let event_name =
    match kind with
    | Laws.Lifecycle_draining -> "draining"
    | Laws.Lifecycle_stopped -> "stopped"
    | Laws.Lifecycle_failing -> "failing"
    | Laws.Lifecycle_paused -> "paused"
    | Laws.Lifecycle_restarting -> "restarting"
    | Laws.Lifecycle_restarted -> "restarted"
    | Laws.Lifecycle_recovered -> "recovered"
    | Laws.Lifecycle_resumed -> "resumed"
  in
  let detail =
    match detail_kind with
    | Laws.Detail_empty -> ""
    | Laws.Detail_drain_complete -> "drain_complete"
    | Laws.Detail_operator_request -> "operator request"
    | Laws.Detail_supervisor_restart_requested -> "supervisor restart requested"
    | Laws.Detail_fiber_launched -> "fiber launched"
    | Laws.Detail_failure_counters_reset -> "failure counters reset"
    | Laws.Detail_fiber_recovered -> "fiber recovered"
    | Laws.Detail_event_name -> event_to_string event
  in
  Log_lifecycle { event_name; detail }
;;

let is_terminal phase = Laws.is_terminal (phase_to_laws phase)

(* ── derive_phase ──────────────────────────────────────── *)

let derive_phase (c : conditions) : phase =
  phase_of_laws (Laws.derive_phase (conditions_to_laws c))
;;

(* ── Condition Updaters ────────────────────────────────── *)

let update_conditions (c : conditions) (ev : event) : conditions =
  conditions_of_laws (Laws.update_conditions (conditions_to_laws c) (event_to_laws ev))
;;

(* ── apply_event ───────────────────────────────────────── *)

let apply_event ~current_phase ~conditions ~event ~now =
  match
    Laws.apply_event
      (phase_to_laws current_phase)
      (conditions_to_laws conditions)
      (event_to_laws event)
  with
  | Laws.Ok_tr step ->
    Ok
      { prev_phase = phase_of_laws step.Laws.prev_phase
      ; new_phase = phase_of_laws step.Laws.new_phase
      ; updated_conditions = conditions_of_laws step.Laws.updated_conditions
      ; entry_actions = List.map (entry_action_of_laws ~event) step.Laws.entry_actions
      ; timestamp = now
      }
  | Laws.Err_tr (Laws.Terminal_state_err current) ->
    Error
      (Terminal_state
         { current = phase_of_laws current; attempted_event = event_to_string event })
  | Laws.Err_tr (Laws.Invalid_transition_err (from_p, to_p)) ->
    let from_phase = phase_of_laws from_p in
    let to_phase = phase_of_laws to_p in
    Error
      (Invalid_transition
         { from_phase
         ; to_phase
         ; reason =
             Printf.sprintf
               "event %s caused derive_phase to produce %s from %s, but this \
                transition is not in the matrix"
               (event_to_string event)
               (phase_to_string to_phase)
               (phase_to_string from_phase)
         })
;;

(* ── JSON Serialization ────────────────────────────────── *)

(* JSON wire encoders extracted to [Keeper_state_machine_json]
   (godfile decomp). No reverse alias - wrapped-library cycle blocks
   it (PR #16880 pattern). External callers reference the sibling. *)

(* ── Mermaid State Diagram ────────────────────────────── *)

(** Maps a phase to the capitalized state ID used in the Mermaid diagram. *)
(* Mermaid rendering extracted to [Keeper_state_machine_mermaid]
   (godfile decomp).  No reverse alias here: wrapped-library sibling
   would create an import cycle (the Keeper_state_machine_rendering
   attempt of 2026-05 hit it). Callers must use the sibling directly. *)

(* --- Attribution envelope conversion (Layer 1) ---
   Keeper FSM is Det by design: non-deterministic measurements are
   already translated into typed events at the boundary before this
   module sees them. See the [event] type docstring. *)

let attribution_of_transition
      ~event
      (result : (transition_result, transition_error) result)
  : Attribution.t
  =
  let event_name = event_to_string event in
  match result with
  | Ok tr ->
    let evidence : Yojson.Safe.t =
      `Assoc
        [ "event", `String event_name
        ; "from_phase", `String (phase_to_string tr.prev_phase)
        ; "to_phase", `String (phase_to_string tr.new_phase)
        ; "timestamp", `Float tr.timestamp
        ]
    in
    Attribution.passed ~origin:Det ~gate:"keeper_fsm" ~evidence
  | Error (Invalid_transition { from_phase; to_phase; reason }) ->
    let evidence : Yojson.Safe.t = `Assoc [ "event", `String event_name ] in
    Attribution.transition_blocked
      ~origin:Det
      ~gate:"keeper_fsm"
      ~evidence
      ~from_state:(phase_to_string from_phase)
      ~to_state:(phase_to_string to_phase)
      ~reason
  | Error (Terminal_state { current; attempted_event }) ->
    let evidence : Yojson.Safe.t =
      `Assoc
        [ "event", `String event_name
        ; "current_phase", `String (phase_to_string current)
        ; "attempted_event", `String attempted_event
        ]
    in
    let reason =
      Printf.sprintf
        "keeper in terminal phase %s, event %s ignored"
        (phase_to_string current)
        attempted_event
    in
    Attribution.policy_failed ~origin:Det ~gate:"keeper_fsm" ~evidence ~reason
  | Error (Precondition_violation { event = ev; reason }) ->
    let evidence : Yojson.Safe.t =
      `Assoc
        [ "event", `String event_name
        ; "precondition_reason", `String reason
        ]
    in
    Attribution.policy_failed ~origin:Det ~gate:"keeper_fsm" ~evidence ~reason
;;
