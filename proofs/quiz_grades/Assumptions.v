(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascQuizGrades Require Import QuizGradeLaws.

Print Assumptions a_choice_counts_in_any_order.
Print Assumptions no_answer_is_lost.
Print Assumptions a_written_answer_is_never_guessed.
Print Assumptions only_a_judgment_changes_a_grade.
Print Assumptions a_failed_grade_is_asked_for_again.
Print Assumptions an_objection_stays_until_it_is_judged.
Print Assumptions every_grade_can_be_objected_to.
Print Assumptions a_result_lands_once.
Print Assumptions a_first_grade_is_not_a_change.
Print Assumptions a_voided_question_never_happened.
Print Assumptions what_was_missed_is_owed.
Print Assumptions every_answer_is_counted_once.
Print Assumptions learned_means_right_on_a_later_day.
Print Assumptions a_miss_waits_for_a_later_day.
Print Assumptions a_longer_window_holds_the_shorter.
Print Assumptions the_card_names_what_was_missed_most.
