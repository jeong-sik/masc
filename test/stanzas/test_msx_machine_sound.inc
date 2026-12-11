; The sound each MSX move made, through Msx_lane: a PSG tone the test's own
; boot ROM plays, its clips against the core run by itself, a restore and the
; waiting-sample bound (RFC "The DOS and MSX viewers play the sound each move
; made", checks 3, 4 and 6).
(test
 (name test_msx_machine_sound)
 (modules test_msx_machine_sound)
 (libraries alcotest unix masc.msx_lane masc.machine_configuration masc.agent_core.digest
  ocaml-msx.msx))
