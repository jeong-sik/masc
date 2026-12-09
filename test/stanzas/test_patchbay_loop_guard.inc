; A saved patch's empty loop stops after one round, out.stalled rings once,
; and progress starts it again (patch cable RFC section 6.2).
(test
 (name test_patchbay_loop_guard)
 (modules test_patchbay_loop_guard)
 (libraries alcotest yojson masc.patchbay masc.patchbay_stage))
