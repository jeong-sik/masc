; The operator quiz against a fake host: the flow (compose, drafts, grading,
; disputes, where each session reads, recovery, pieces and frames) and the
; worker's four tools. The fake host module is shared by the four tests,
; which is why they are one stanza.

(tests
 (names
  test_operator_quiz_flow
  test_operator_quiz_flow_reads
  test_operator_quiz_flow_results
  test_operator_quiz_worker)
 (modules
  test_operator_quiz_flow
  test_operator_quiz_flow_reads
  test_operator_quiz_flow_results
  test_operator_quiz_worker
  operator_quiz_fake_host)
 (action (run %{test}))
 (libraries
  alcotest
  base64
  digestif
  masc.addon_records
  masc.operator_quiz
  masc.operator_quiz_worker
  mcp_protocol
  yojson))
