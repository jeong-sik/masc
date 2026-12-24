(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalTone Require Import SignalToneLaws.

Print Assumptions one_tone_stands_out.
Print Assumptions a_key_is_its_two_tones.
Print Assumptions silence_tells_nothing.
Print Assumptions told_tones_are_apart.
Print Assumptions a_tone_after_a_rest_is_told.
