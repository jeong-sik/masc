(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalTopics Require Import SignalTopicLaws.

Print Assumptions a_filter_covers_its_topics.
Print Assumptions a_wildcard_leaves_the_brokers_own.
Print Assumptions only_wanted_messages_ring.
