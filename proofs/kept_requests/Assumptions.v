(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascKeptRequests Require Import KeptRequestLaws.

Print Assumptions a_request_has_one_judgment.
Print Assumptions no_answer_is_taken_back.
Print Assumptions nothing_is_made_up.
Print Assumptions asking_again_changes_nothing.
Print Assumptions an_id_is_not_used_twice.
Print Assumptions an_unsure_worker_tells_nothing.
Print Assumptions a_request_that_waits_can_be_listed.
Print Assumptions a_request_waits_only_while_it_fits.
Print Assumptions every_waiting_request_is_listed_once.
Print Assumptions a_page_fits_its_reply.
