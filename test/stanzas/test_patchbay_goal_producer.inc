; The Goal ledger producer (stages RFC section 7.3): ledger rows reach the
; engine and wake the Keeper on a goal:<id> cable, the cursor file moves only
; after the engine saves, and a started producer reads after every Goal write.

(test
 (name test_patchbay_goal_producer)
 (modules test_patchbay_goal_producer)
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps masc.patchbay
  masc.patchbay_stage masc.patchbay_task_input masc.patchbay_fusion masc.fusion_core masc_schedule fs_compat_internal))
