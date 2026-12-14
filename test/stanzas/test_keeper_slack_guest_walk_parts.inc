; The parts of a Slack guest walk that are not the walk itself: the name it
; runs under, its system prompt and first messages, the host it borrows, where
; its base path lies, and the removal of the official-client folders its base
; path leaves in the config directory, on real files in temporary directories.
; No network.

(test
 (name test_keeper_slack_guest_walk_parts)
 (modules test_keeper_slack_guest_walk_parts)
 (libraries masc_test_deps))
