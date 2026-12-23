(test
 (name test_operator_quiz_golden)
 (modules test_operator_quiz_golden operator_quiz_fake_host)
 (libraries alcotest base64 digestif masc.addon_records masc.iana_zone masc.operator_quiz old_operator_quiz yojson))
