From MascWriterRecovery Require Import WriterRecoveryLaws.

Print Assumptions matches_iff.
Print Assumptions current_iff.
Print Assumptions replay_iff.
Print Assumptions revision_disagrees.
Print Assumptions started_never_replays.
Print Assumptions ready_exact.
Print Assumptions recovery_idempotent.
Print Assumptions publication_required.
Print Assumptions boot_table.
Print Assumptions Tail.accepts_iff.
Print Assumptions Tail.held_slot.
Print Assumptions Tail.no_cut_on_replacement.
Print Assumptions Tail.fresh_only_at_zero.
Print Assumptions Tail.refused_then_restored.
Print Assumptions Receipt.same_slot.
Print Assumptions Receipt.other_slot.
Print Assumptions Receipt.confirmed_predecessor.
Print Assumptions Receipt.exact_baseline.
Print Assumptions Receipt.suffix_is_not_a_checkpoint.
Print Assumptions Receipt.no_false_receipt.
