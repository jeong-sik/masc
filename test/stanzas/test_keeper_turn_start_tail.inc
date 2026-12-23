; A turn reads its saved history back to where its requests start, and takes
; from that tail what the whole history gives.

(test
 (name test_keeper_turn_start_tail)
 (modules test_keeper_turn_start_tail)
 (libraries closed_turns_fixture masc_test_deps))
