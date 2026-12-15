From MascQueueOperation Require Import QueueOperationLaws.

Print Assumptions accepts_iff.
Print Assumptions turn_iff.
Print Assumptions withdrawal_iff.
Print Assumptions keep_iff.
Print Assumptions available_iff.
Print Assumptions retired_busy.
Print Assumptions transfer_kept.
Print Assumptions intrinsic_ack_kept.
Print Assumptions dropped_iff.
Print Assumptions external_kept.
Print Assumptions internal_never_external.
Print Assumptions retired_iff.
Print Assumptions compact_monotone.
Print Assumptions new_claim_visible.
Print Assumptions transfer_visible.
Print Assumptions automation_does_not_accumulate.
Print Assumptions PausedAck.fresh_iff.
Print Assumptions PausedAck.replayed_iff.
Print Assumptions PausedAck.incomplete_iff.
Print Assumptions PausedAck.failed_first_stays_incomplete.
Print Assumptions PausedAck.settled_skips_publication.
Print Assumptions PausedAck.clock_mismatch_ignores_callbacks.
Print Assumptions PausedAck.still_pending_iff.
Print Assumptions PausedAck.failure_then_repair.
