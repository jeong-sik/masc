; The Goal ledger as the patchbay reads it (stages RFC section 7.3): the cursor
; rules, the signal each row kind rings, and when the Goal revision digest
; changes.

(test
 (name test_patchbay_goal_source)
 (modules test_patchbay_goal_source)
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps masc.patchbay
  masc.patchbay_stage))
