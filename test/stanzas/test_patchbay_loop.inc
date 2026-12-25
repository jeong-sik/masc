; A patch whose cables close a loop that turns with no Keeper choosing a step
; is refused when it is saved, and the routing engine keeps back the delivery
; that would close one under the rosters it is given. The rows are read under
; two rosters.
(test
 (name test_patchbay_loop)
 (modules test_patchbay_loop)
 (libraries alcotest masc.patchbay masc.patchbay_stage masc.patchbay_loop_laws unix masc.fs_compat))
