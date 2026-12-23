(test
 (name test_operator_quiz_golden)
 (modules test_operator_quiz_golden old_quiz_session old_quiz_grading old_quiz_rows old_quiz_projection)
 (libraries alcotest masc.addon_records masc.iana_zone masc.operator_quiz masc.result_list masc.quiz_grade_laws yojson))
