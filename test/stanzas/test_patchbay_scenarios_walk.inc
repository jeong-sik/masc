; The office scenarios under fixtures/patchbay_scenarios, run through the
; routing engine: which Keeper each step wakes and through which cable, and
; that every cable of a scenario rings somewhere in its walk.
(test
 (name test_patchbay_scenarios_walk)
 (modules test_patchbay_scenarios_walk)
 (deps
  (source_tree fixtures/patchbay_scenarios))
 (libraries alcotest masc.failure_progress_laws masc.patchbay
  masc.patchbay_stage))
