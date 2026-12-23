(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascKeeperStateMachine Require Import KeeperStateMachineLaws.
From MascKeeperStateMachine Require Composition.

Print Assumptions stopped_is_terminal_and_forever.
Print Assumptions work_capable_iff_running.
Print Assumptions derive_phase_running_iff.
Print Assumptions derive_phase_authority_invariants.
Print Assumptions apply_event_ok_step_invariants.
Print Assumptions clear_preserves_phase.
Print Assumptions fiber_started_resets_per_fiber_and_preserves_pause.
Print Assumptions stop_requested_monotonic_within_fiber_life.
Print Assumptions crashed_must_traverse_restarting.
Print Assumptions draining_exit_dichotomy.
Print Assumptions paused_resume_exposes_latent_blockers.
Print Assumptions set_clear_completeness.
Print Assumptions universal_recovery_or_close_reachability.
Print Assumptions plan_from_one_entry.
Print Assumptions stopped_does_not_need_phase.
Print Assumptions Composition.Gate.audit.
Print Assumptions Composition.Gate.trace_safe.
Print Assumptions Composition.Gate.gate_receipt.
Print Assumptions Composition.Gate.routed_iff.
Print Assumptions Composition.Gate.same_fiber.
Print Assumptions Composition.Gate.stopped_trace_cannot_route.
Print Assumptions Composition.Gate.restart_preserves_pause.
Print Assumptions Composition.Gate.recovery_or_skip.
Print Assumptions Composition.Gate.mixed_entries_control.
Print Assumptions Composition.Gate.observed_route.

Print Assumptions Advice.effect_first.
Print Assumptions Advice.stop_before_recovery.
Print Assumptions Advice.stopped_clean.
Print Assumptions Advice.inconsistent_observation.
Print Assumptions Advice.empty_wait.
Print Assumptions Advice.running_turn.
Print Assumptions Advice.recovery_iff.
Print Assumptions Advice.idle_probe_iff.
