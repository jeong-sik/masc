(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascReferenceSweep Require Import ReferenceSweepLaws.

Print Assumptions what_a_stored_record_leads_to_stays.
Print Assumptions what_only_deleted_records_led_to_goes.
