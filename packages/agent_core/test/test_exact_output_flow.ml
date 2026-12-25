let () =
  Alcotest.run
    "exact-output-flow"
    (List.concat
       [ Test_exact_output_flow_formats.suites
       ; Test_exact_output_flow_candidates.suites
       ; Test_exact_output_flow_measurement.suites
       ; Test_exact_output_flow_settlement.suites
       ; Test_exact_output_flow_refusals.suites
       ; Test_exact_output_flow_observed_responses.suites
       ; Test_exact_output_flow_permits.suites
       ])
