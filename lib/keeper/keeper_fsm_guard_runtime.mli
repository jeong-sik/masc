(** Runtime safety wrapper for FSM invariant guard helpers.

    [wrap_unit] runs a [unit -> unit] guard thunk under a fail-closed contract:
    any exception escaping the thunk ([Assert_failure] from heartbeat guards,
    [Invalid_argument] from string-message validators, or the typed
    [Turn_phase_transition_violation]) bumps the
    [Otel_metric_store.metric_fsm_guard_violation] counter labelled with
    [action] / [stage], and is re-raised unchanged.  FSM contract
    violations are fail-closed in production and tests;
    [MASC_FSM_GUARD_ASSERT] is no longer a runtime soft-mode escape hatch.
    The catch is widened to all exceptions (rather than naming the typed
    ones) because [Keeper_registry] already depends on this module, so a
    back-reference would form a dependency cycle.

    The thunk is expected to evaluate an invariant check and return [unit]. *)

val wrap_unit : action:string -> stage:string -> (unit -> unit) -> unit
