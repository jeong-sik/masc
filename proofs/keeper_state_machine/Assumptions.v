(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascKeeperStateMachine Require Import KeeperStateMachineLaws.

Print Assumptions stopped_is_terminal_and_forever.
Print Assumptions work_capable_iff_running_or_failing.
Print Assumptions derive_phase_running_iff.
Print Assumptions derive_phase_authority_invariants.
Print Assumptions apply_event_ok_step_invariants.
Print Assumptions failure_observations_never_pause_stop_or_kill.
Print Assumptions context_and_clear_preserve_phase.
Print Assumptions fiber_started_resets_per_fiber_and_preserves_pause.
Print Assumptions stop_requested_monotonic_within_fiber_life.
Print Assumptions crashed_must_traverse_restarting.
Print Assumptions draining_exit_dichotomy.
Print Assumptions paused_resume_exposes_latent_blockers.
Print Assumptions set_clear_completeness.
Print Assumptions universal_recovery_or_close_reachability.
