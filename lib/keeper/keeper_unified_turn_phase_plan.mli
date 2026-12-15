(** Phase-gate turn plan helpers for [Keeper_unified_turn]. *)

(** The decision recorded in the manifest and used for dispatch. *)
type 'phase plan = private
  | Supervisor_stopped
  | Registry_phase_missing
  | Phase_not_executable of 'phase
  | Phase_executable of 'phase

type turn_plan = Keeper_state_machine.phase plan

(** Look up one entry and test the stop cell of that entry before
    reading its phase. A missing entry cannot be rescued by observing
    a later registration under the same Keeper name. *)
val observe :
  stopped:('entry -> bool) ->
  phase:('entry -> Keeper_state_machine.phase) ->
  (unit -> 'entry option) ->
  turn_plan

val turn_plan_manifest_status : turn_plan -> string
val turn_plan_manifest_decision : turn_plan -> Yojson.Safe.t
