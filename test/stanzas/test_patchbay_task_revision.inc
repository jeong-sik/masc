; A Task's revision digest follows what each transition says: after a
; rejection, a resubmission with a new result, new evidence or new notes
; passes Sample & Hold and the same resubmission does not, nor does the same
; submission sent again while the first waits. A claim by another Keeper
; passes.
(test
 (name test_patchbay_task_revision)
 (modules test_patchbay_task_revision)
 (libraries masc_test_deps))
