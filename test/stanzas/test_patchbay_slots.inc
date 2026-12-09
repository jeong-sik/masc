; A cable remembers what it delivered per subject and per sender, so two
; Keepers that wake each other stop after each has sent once (patch cable
; RFC section 6.2-1).
(test
 (name test_patchbay_slots)
 (modules test_patchbay_slots)
 (libraries alcotest yojson masc.patchbay masc.patchbay_stage))
