; A Task move's details name its handoff by a digest. The Task's revision
; digest is made from those details, and the task log and the audit log write
; them too.
(test
 (name test_patchbay_task_revision)
 (modules test_patchbay_task_revision)
 (libraries masc_test_deps masc_schedule masc.patchbay_stage))
