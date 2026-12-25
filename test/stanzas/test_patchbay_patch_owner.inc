; A person's patch names them as its owner: the parser reads the owner, a
; save writes the owner the server settles and refuses another person's
; patch, and the engine hands an owned patch's rows to its owner's Keepers.
(test
 (name test_patchbay_patch_owner)
 (modules test_patchbay_patch_owner)
 (libraries alcotest masc.patchbay masc.patchbay_stage masc.patchbay_loop_laws masc.fs_compat))
