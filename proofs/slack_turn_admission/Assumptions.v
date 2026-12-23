(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSlackTurnAdmission Require Import SlackTurnAdmissionLaws.
From MascSlackTurnAdmission Require Composition.

Print Assumptions a_refused_or_unplaced_writer_never_runs.
Print Assumptions a_guest_turn_is_only_for_a_guest.
Print Assumptions a_person_keeper_runs_only_as_the_allowed_person.
Print Assumptions a_person_keeper_changes_only_for_a_guest.
Print Assumptions an_operator_keeper_changes_only_for_a_guest_or_a_refused_or_unplaced_writer.
Print Assumptions uncertainty_is_only_for_an_unread_judgment.

Print Assumptions Composition.Guest.opening.
Print Assumptions Composition.Guest.resumed_writer_visible.
Print Assumptions Composition.Guest.approval_bound.
Print Assumptions Composition.Guest.unread_decision.
Print Assumptions Composition.Guest.matching_rule.
Print Assumptions Composition.Guest.registered_owner_check.
Print Assumptions Composition.Guest.guest_cannot_approve.
Print Assumptions Composition.GuestAction.a_guest_is_left_to_a_person.
Print Assumptions Composition.GuestAction.runs_only_after_an_approval.
