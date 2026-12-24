(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascBrowserInput Require Import BrowserInputLaws.

Print Assumptions settled_means_everything_was_let_go.
Print Assumptions a_step_without_a_clean_answer_is_never_settled.
Print Assumptions a_later_answer_never_undoes_a_doubt.
Print Assumptions a_clean_action_is_settled.
Print Assumptions a_refused_press_changes_nothing.
Print Assumptions a_late_answer_changes_nothing.
Print Assumptions a_window_of_another_command_settles_nothing.
Print Assumptions the_script_is_not_taken_at_its_word.
