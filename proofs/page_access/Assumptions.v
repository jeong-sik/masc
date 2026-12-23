(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPageAccess Require Import PageAccessLaws.
From MascPageAccess Require Composition.

Print Assumptions another_name_gets_no_answer.
Print Assumptions only_the_page_itself_acts.
Print Assumptions another_site_only_leads_to_the_page.

Print Assumptions Composition.only_the_workers_page_speaks_for_the_camera.
Print Assumptions Composition.only_a_click_on_that_page_opens_the_camera.
Print Assumptions Composition.another_site_leaves_the_preview_as_it_is.
Print Assumptions Composition.another_site_is_sent_no_frame.
