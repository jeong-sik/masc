; The Keeper's meter line: what its turn has spent and how long it has run.
; An unreported count stays unknown and is never written as zero.

(test
 (name test_keeper_turn_meter)
 (modules test_keeper_turn_meter)
 (libraries alcotest mtime masc masc_test_deps))
