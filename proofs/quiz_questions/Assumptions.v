(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascQuizQuestions Require Import QuizQuestionLaws.

Print Assumptions a_question_with_choices_can_be_answered.
Print Assumptions a_question_in_words_says_what_counts.
Print Assumptions nothing_shown_is_blank.
Print Assumptions every_quote_was_read.
