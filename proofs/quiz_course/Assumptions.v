(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascQuizCourse Require Import QuizCourseLaws.

Print Assumptions an_ended_quiz_never_changes.
Print Assumptions a_question_on_the_screen_stays.
Print Assumptions a_new_quiz_replaces_only_an_unwritten_one.
Print Assumptions only_an_ended_quiz_waits_for_nothing.
Print Assumptions only_an_item_that_waits_is_left_out.
Print Assumptions everything_wanted_is_asked_for.
Print Assumptions nothing_waits_behind_an_open_question.
Print Assumptions a_quiz_gives_up_only_with_nothing_to_ask.
Print Assumptions a_refused_request_comes_back_smaller.
Print Assumptions asking_the_author_ends.
Print Assumptions what_is_owed_and_new_is_kept.
Print Assumptions never_more_than_asked_for.
Print Assumptions no_item_twice_in_one_quiz.
Print Assumptions every_question_is_accounted_for.
Print Assumptions a_question_is_refused_only_for_its_reason.
Print Assumptions questions_are_numbered_in_order.
Print Assumptions a_quiz_is_asked_whole.
