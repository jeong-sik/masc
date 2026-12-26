let () =
  Alcotest.run
    "anthropic-input-token-count"
    (List.concat
       [ Test_anthropic_input_token_count_request.suites
       ; Test_anthropic_input_token_count_admission.suites
       ; Test_anthropic_input_token_count_agent.suites
       ; Test_anthropic_input_token_count_narrower.suites
       ])
