(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPageAccess Require Import PageAccessLaws.

Print Assumptions another_name_gets_no_answer.
Print Assumptions only_the_page_itself_acts.
Print Assumptions another_site_only_leads_to_the_page.
