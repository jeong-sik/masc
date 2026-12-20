(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascGroupMembership Require Import GroupMembershipLaws.
From MascGroupMembership Require Composition.

Print Assumptions stored_group_was_checked_or_kept.
Print Assumptions keeper_up_checks_what_it_stores.
Print Assumptions keeper_up_update_keeps_the_group.
Print Assumptions declaration_checks_what_it_stores.
Print Assumptions locked_checks_keep_every_group_on_a_file.
Print Assumptions every_plan_ascends.
Print Assumptions group_writers_take_the_group_lock.
Print Assumptions keeper_rewriters_take_the_manifest_lock.
Print Assumptions no_wait_cycle.
Print Assumptions bug_keeper_up_checks_outside_the_lock.
Print Assumptions bug_delete_checks_outside_the_lock.
Print Assumptions bug_delete_ignores_a_pending_journal.
Print Assumptions bug_group_lock_after_the_manifest_lock.
Print Assumptions bug_keeper_patch_without_the_manifest_lock.
Print Assumptions Composition.group_hears_checked_or_unchanged.
Print Assumptions Composition.clear_never_hears.
Print Assumptions Composition.omitted_update_hears_old.
