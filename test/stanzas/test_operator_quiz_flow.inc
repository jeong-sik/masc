; The operator quiz's flow against a fake host: compose, drafts, grading,
; disputes, where each session reads, recovery, pieces and frames. The fake
; host module is shared by the three tests, which is why they are one stanza.

(tests
 (names test_operator_quiz_flow test_operator_quiz_flow_reads test_operator_quiz_flow_results)
 (modules test_operator_quiz_flow test_operator_quiz_flow_reads test_operator_quiz_flow_results
  operator_quiz_fake_host)
 (action (run %{test}))
 (libraries alcotest base64 digestif masc.addon_records masc.operator_quiz yojson))
