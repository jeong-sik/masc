(test
 (name test_addon_records)
 (modules test_addon_records old_rows old_projection)
 (libraries alcotest digestif masc.addon_records masc.iana_zone masc.operator_quiz masc.quiz_grade_laws masc.result_list yojson))
