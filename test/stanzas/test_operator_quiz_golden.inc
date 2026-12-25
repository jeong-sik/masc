(test
 (name test_operator_quiz_golden)
 (modules test_operator_quiz_golden)
 (deps (source_tree fixtures/operator_quiz))
 (libraries alcotest masc.addon_records masc.fs_compat masc.iana_zone masc.operator_quiz yojson))
