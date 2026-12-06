(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascServerStateProduct Require Import ServerStateProductLaws.

Print Assumptions all_enumerations_complete_and_nodup.
Print Assumptions lifecycle_stopped_absorbing.
Print Assumptions lifecycle_monotone_rank.
Print Assumptions lifecycle_applied_iff_exact_3_edges.
Print Assumptions readiness_applied_iff_toggle.
Print Assumptions initial_product_invariants_ok.
Print Assumptions product_invariants_ok_iff_three_clauses.
Print Assumptions step_lifecycle_preserves_invariants.
Print Assumptions step_lazy_preserves_invariants.
Print Assumptions step_readiness_preserves_invariants.
Print Assumptions derive_startup_phase_non_blocking_iff.
Print Assumptions derive_startup_phase_degraded_and_lazy_iff.
Print Assumptions tla_ss_safety_invariant.
Print Assumptions tla_ss_stopped_forever_and_draining_resolves.
Print Assumptions bug_ready_while_booting_violates_i1.
