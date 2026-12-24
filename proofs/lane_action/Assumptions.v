(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascLaneAction Require Import LaneActionLaws.

Print Assumptions no_effect_requires_no_transfer.
Print Assumptions confirmed_requires_answer_and_finished_io.
Print Assumptions an_interrupted_transfer_leaves_an_unknown_receipt.
Print Assumptions a_lost_result_after_a_transfer_is_unknown.
Print Assumptions only_a_request_without_a_receipt_is_taken.
Print Assumptions a_settled_receipt_stays.
Print Assumptions every_change_moves_forward.
Print Assumptions the_worker_is_called_at_most_once.
Print Assumptions a_confirmed_receipt_had_one_call_and_its_answer.
Print Assumptions no_effect_means_no_call_or_the_package_said_so.
Print Assumptions a_lost_owner_is_never_called_again.
Print Assumptions a_lost_owner_settles_every_open_receipt.
