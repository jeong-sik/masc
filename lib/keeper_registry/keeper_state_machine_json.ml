(* Keeper state-machine JSON wire encoders.

   Used by the keeper composite observer + transition audit + dashboard
   surface to ship FSM events / conditions / transitions to UI / logs.

   Extracted from [Keeper_state_machine] (godfile decomp). Pure mapping
   over typed FSM values. No reverse alias in parent - wrapped-library
   cycle blocked the alias (see PR #16880 keeper_state_machine_mermaid
   for the same pattern + rationale). External callers reference this
   module directly. *)

open Keeper_state_machine

let phase_to_json p = `String (phase_to_string p)

let conditions_to_json (c : conditions) =
  `Assoc
    [ "launch_pending", `Bool c.launch_pending
    ; "fiber_alive", `Bool c.fiber_alive
    ; "operator_paused", `Bool c.operator_paused
    ; "stop_requested", `Bool c.stop_requested
    ; "restart_requested", `Bool c.restart_requested
    ; "drain_complete", `Bool c.drain_complete
    ]
;;

let event_to_json (ev : event) : Yojson.Safe.t =
  let obj typ fields = `Assoc (("type", `String typ) :: fields) in
  match ev with
  | Operator_pause -> obj "operator_pause" []
  | Operator_resume -> obj "operator_resume" []
  | Stop_requested -> obj "stop_requested" []
  | Drain_complete -> obj "drain_complete" []
  | Fiber_started -> obj "fiber_started" []
  | Fiber_terminated r -> obj "fiber_terminated" [ "outcome", `String r.outcome ]
  | Supervisor_restart_attempt r ->
    obj "supervisor_restart_attempt" [ "attempt", `Int r.attempt ]
  | Operator_clear_requested r ->
    obj
      "operator_clear_requested"
      [ "preserve_system", `Bool r.preserve_system; "reason", `String r.reason ]
;;
