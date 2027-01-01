; The operator quiz against a fake host: the flow (compose, drafts, grading,
; disputes, where each session reads, recovery, pieces and frames) and the
; worker's tools and reply frame. The fake host and the worker harness
; are shared by the tests, which is why they are one stanza.

(tests
 (names
  test_operator_quiz_flow
  test_operator_quiz_flow_reads
  test_operator_quiz_flow_results
  test_operator_quiz_flow_python
  test_operator_quiz_study
  test_operator_quiz_worker
  test_operator_quiz_worker_writes
  test_operator_quiz_pages
  test_operator_quiz_worker_frame)
 (modules
  test_operator_quiz_flow
  test_operator_quiz_flow_reads
  test_operator_quiz_flow_results
  test_operator_quiz_flow_python
  test_operator_quiz_study
  test_operator_quiz_worker
  test_operator_quiz_worker_writes
  test_operator_quiz_pages
  test_operator_quiz_worker_frame
  operator_quiz_fake_host
  operator_quiz_file_versions
  operator_quiz_review_grants
  operator_quiz_study_notes
  operator_quiz_worker_harness)
 (action (run %{test}))
 (libraries
  alcotest
  base64
  digestif
  eio
  eio_main
  masc.addon_records
  masc.fs_compat
  masc.lane_addon_call_context
  masc.lane_worker_reply
  masc.operator_quiz
  masc.operator_quiz_worker
  mcp_protocol
  mcp_protocol.eio
  unix
  yojson))
