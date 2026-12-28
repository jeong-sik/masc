(library
 (name patch_assistant_cases)
 (modules patch_assistant_cases)
 (libraries alcotest masc.patchbay masc.patchbay_stage masc.otoml_strings otoml yojson))

(executable
 (name score_patch_assistant)
 (modules score_patch_assistant)
 (libraries patch_assistant_cases masc.patchbay yojson))

(test
 (name test_patch_assistant_eval)
 (modules test_patch_assistant_eval)
 (deps score_patch_assistant.exe
       (source_tree fixtures/patch_assistant_eval) (source_tree fixtures/patch_assistant_edits))
 (libraries alcotest patch_assistant_cases masc.patchbay masc.patchbay_stage unix yojson))
