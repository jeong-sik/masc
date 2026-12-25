; The sound each MSX move made, through Msx_lane: a PSG tone the test's own
; boot ROM plays, its clips against the core run by itself, a restore and the
; waiting-sample bound (RFC "The DOS and MSX viewers play the sound each move
; made", checks 3, 4 and 6). MSX-MUSIC's ROM from the BIOS directory sits at
; slot 3-1 page 1, and a directory without it leaves slot 3-1 empty.
(test
 (name test_msx_machine_sound)
 (modules test_msx_machine_sound)
 (libraries masc.machine_checkpoint alcotest unix masc.msx_lane masc.machine_configuration masc.agent_core.digest
  ocaml-msx.msx
  masc.fs_compat))
