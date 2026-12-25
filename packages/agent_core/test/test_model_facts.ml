let () =
  Alcotest.run
    "model facts"
    (List.concat
       [ Test_capabilities_rules.suites
       ; Test_capability_profile.suites
       ; Test_capability_vocab.suites
       ; Test_model_catalog_rows.suites
       ; Test_pricing.suites
       ; Test_input_budget_rules.suites
       ; Test_provider_http_codec.suites
       ])
;;
