(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascRecordReading Require Import RecordReadingLaws.

Print Assumptions reading_ends_when_everything_was_read.
Print Assumptions each_read_is_granted_and_new.
Print Assumptions a_session_starts_where_the_last_one_stopped.
Print Assumptions a_session_starts_over_only_without_a_place.
