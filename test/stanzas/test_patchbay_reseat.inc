; Reseating rewrites every place a patch names a seat, and the parser a save
; goes through decides whether the result is a patch.
(test
 (name test_patchbay_reseat)
 (modules test_patchbay_reseat)
 (libraries alcotest masc.patchbay masc.patchbay_stage))
