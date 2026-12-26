(library
 (name patch_assistant_cases)
 (modules patch_assistant_cases)
 (libraries alcotest masc.patchbay masc.patchbay_stage masc.otoml_strings otoml))

(test
 (name test_patch_assistant_eval)
 (modules test_patch_assistant_eval)
 (deps (source_tree fixtures/patch_assistant_eval))
 (libraries alcotest patch_assistant_cases masc.patchbay masc.patchbay_stage))
