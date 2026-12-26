(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascJudgeEvidence Require Import JudgeEvidenceLaws.

Print Assumptions what_is_not_shown_is_counted.
Print Assumptions room_is_not_left_unused.
Print Assumptions what_is_shown_has_room.
Print Assumptions dropping_early_changes_no_question.
Print Assumptions texts_may_be_dropped_early.
Print Assumptions bug_stepping_over_hides_a_newer_call.
