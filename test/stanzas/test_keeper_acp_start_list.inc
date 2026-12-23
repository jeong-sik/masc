; The list a fresh ACP session starts from: the handoff list opens after the
; last turn Memory read, found by turn.

(test
 (name test_keeper_acp_start_list)
 (modules test_keeper_acp_start_list)
 (libraries closed_turns_fixture masc_test_deps))
