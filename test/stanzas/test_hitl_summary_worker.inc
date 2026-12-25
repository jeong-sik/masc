(test
 (name test_hitl_summary_worker)
 (modules
   test_hitl_summary_worker
   test_hitl_summary_worker_cli
   test_hitl_summary_worker_context
   test_hitl_summary_worker_fixture
   test_hitl_summary_worker_flow
   test_hitl_summary_worker_outcomes)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  alcotest
  masc
  masc_test_deps
  exact_output_fixture
  eio_main
  unix))
