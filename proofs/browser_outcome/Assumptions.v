(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascBrowserOutcome Require Import BrowserOutcomeLaws.

Print Assumptions nothing_done_is_true.
Print Assumptions a_touched_page_is_never_denied.
Print Assumptions a_run_that_never_began_is_safe_to_repeat.
Print Assumptions a_move_that_was_sent_is_never_denied.
Print Assumptions a_new_tab_is_never_forgotten.
Print Assumptions a_step_is_done_only_with_evidence.
Print Assumptions a_stopped_command_tells_the_truth.
Print Assumptions a_task_is_ended_at_most_once.
Print Assumptions no_page_after_the_end.
