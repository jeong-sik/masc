(* Runtime safety wrapper for FSM invariant guard helpers.

   See keeper_fsm_guard_runtime.mli for the contract. *)

let bump_counter ~action ~stage =
  Otel_metric_store.inc_counter
    Otel_metric_store.metric_fsm_guard_violation
    ~labels:[ "action", action; "stage", stage ]
    ()
;;

(* Any exception escaping an FSM guard helper is the
   spec-violation channel for instrumentation purposes: the wrapped thunk's
   only job is to validate an invariant or dispatch a (from, to) pair against
   a total resolver and raise on a forbidden state.  Callers raise
   [Assert_failure] (direct heartbeat guards), [Invalid_argument] (validators
   embedding the pair in a string), or the typed
   [Turn_phase_transition_violation]; naming it here would create a
   module dependency cycle ([Keeper_registry] already depends on this
   module), so the catch is widened to all exceptions.  The counter is
   bumped and the exception re-raised with its original backtrace intact
   ([bump_counter] runs a [Otel_metric_store.inc_counter] call in between, which
   would otherwise clobber [Printexc]'s current backtrace). *)
let wrap_unit ~action ~stage thunk =
  try thunk () with
  | exn ->
    let bt = Printexc.get_raw_backtrace () in
    bump_counter ~action ~stage;
    Printexc.raise_with_backtrace exn bt
;;
