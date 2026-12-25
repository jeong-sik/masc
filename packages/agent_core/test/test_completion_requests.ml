let () =
  Alcotest.run
    "completion requests"
    (List.concat
       [ Test_complete_common.suites
       ; Test_complete_sampling.suites
       ; Test_complete_sync.suites
       ; Test_exact_output_attempt_usage.suites
       ; Test_exact_output_catalog_binding.suites
       ; Test_exact_output_declared_headers.suites
       ; Test_exact_output_generation_receipt.suites
       ; Test_exact_output_measurement_transport.suites
       ; Test_exact_output_plan.suites
       ])
;;
