let () =
  Alcotest.run
    "Hitl_summary_worker"
    (List.concat
       [ Test_hitl_summary_worker_context.suites
       ; Test_hitl_summary_worker_flow.suites
       ; Test_hitl_summary_worker_cli.suites
       ; Test_hitl_summary_worker_outcomes.suites
       ])
