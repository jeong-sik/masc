(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPatchbayJoin Require Import PatchbayJoinLaws.

Print Assumptions upsert_present.
Print Assumptions upsert_count_once.
Print Assumptions upsert_keeps_others.
Print Assumptions upsert_absent_length.
Print Assumptions complete_true_iff.
Print Assumptions complete_nil_false.
Print Assumptions complete_mono.
Print Assumptions join_decide_release_iff.
Print Assumptions join_decide_matches_complete.
Print Assumptions upsert_decide_append_iff_absent.
Print Assumptions join_enumerations_complete_and_nodup.
