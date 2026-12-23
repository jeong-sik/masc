(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascBrowserSpace Require Import BrowserSpaceLaws.

Print Assumptions only_a_named_space_is_claimed.
Print Assumptions an_operators_space_is_never_opened.
Print Assumptions every_operators_space_is_told.
Print Assumptions a_named_space_can_be_claimed.
Print Assumptions a_name_comes_back_once_the_operator_lets_it_go.
Print Assumptions a_name_the_operator_took_is_not_opened.
Print Assumptions nothing_is_opened_blindly.
Print Assumptions a_space_is_made_only_where_there_is_none.
Print Assumptions a_worker_serves_only_the_declared_space.
Print Assumptions only_what_may_be_opened_is_opened_again.
Print Assumptions a_space_that_is_there_is_served.
