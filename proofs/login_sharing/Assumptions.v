(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascLoginSharing Require Import LoginSharingLaws.

Print Assumptions sharing_touches_only_the_chosen.
Print Assumptions a_chosen_keeper_is_never_left_without.
Print Assumptions then_they_all_read_the_same.
Print Assumptions a_login_is_read_from_one_place.
Print Assumptions a_new_login_reaches_only_its_users.
Print Assumptions leaving_brings_nothing_back.
Print Assumptions leaving_is_complete.
Print Assumptions leaving_changes_nobody_else.
Print Assumptions deleting_brings_nothing_back.
Print Assumptions a_later_login_reaches_nobody.
Print Assumptions a_shared_name_was_free.
Print Assumptions a_shared_login_starts_on_a_free_name.
Print Assumptions its_own_login_is_the_one_it_reads.
Print Assumptions nothing_is_revoked_unasked.
Print Assumptions a_kept_login_still_works.
Print Assumptions a_dropped_answer_ends_the_login.
Print Assumptions the_same_link_reads_the_same_place.
Print Assumptions whoever_was_taken_off_stays_off.
Print Assumptions the_others_go_on.
Print Assumptions one_renewal_reaches_everybody.
Print Assumptions a_new_login_is_never_taken_for_a_renewal.
