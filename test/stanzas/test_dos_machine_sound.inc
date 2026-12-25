; The sound each DOS move made, through Dos_lane: a tone program's clips
; against the tone, against other cuts of the same run, and against the core
; run by itself (RFC "The DOS and MSX viewers play the sound each move made",
; checks 2 to 6).
(test
 (name test_dos_machine_sound)
 (modules test_dos_machine_sound)
 (libraries alcotest unix masc.dos_lane masc.machine_configuration masc.machine_checkpoint
  masc.agent_core.digest ocaml-dos.dosmachine ocaml-dos.cpu86core masc.fs_compat))
