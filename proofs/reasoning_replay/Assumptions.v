(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascReasoningReplay Require Import ReasoningReplayLaws.

Print Assumptions newest_caller_correct.
Print Assumptions last_caller_at.
Print Assumptions latest_caller_iff.
Print Assumptions filter_preserves_boundary.
Print Assumptions unbounded_iff.
Print Assumptions open_exchange_iff.
Print Assumptions closed_prior_iff.
Print Assumptions gate_without_tools_sends_no_reasoning_text.
Print Assumptions gate_with_tools_keeps_the_policy.
Print Assumptions no_gate_keeps_the_policy.
Print Assumptions gate_keeps_opaque_state.
Print Assumptions tools_request_replays_every_compatible_message.
Print Assumptions admitted_required_open_message_is_replayed.
Print Assumptions closed_prior_source_change_is_excluded.
Print Assumptions no_replay_admits_every_source_change.
Print Assumptions refuse_required_only_for_a_required_open_message.
Print Assumptions replayed_reasoning_has_a_compatible_source.
Print Assumptions replayed_reasoning_is_selected.
Print Assumptions opaque_state_never_sends_reasoning_text.
Print Assumptions latest_turn_selection_within_all_history.
Print Assumptions all_history_selection_within_every_message.
Print Assumptions required_messages_are_selected.
