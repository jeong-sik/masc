let () =
  Alcotest.run "runtime_config_validity"
    (List.concat
       [ Test_runtime_config_validity_catalog.suites
       ; Test_runtime_config_validity_context.suites
       ; Test_runtime_config_validity_exact_lanes.suites
       ; Test_runtime_config_validity_clients.suites
       ; Test_runtime_config_validity_thinking.suites
       ; Test_runtime_config_validity_limits.suites
       ; Test_runtime_config_validity_saves.suites
       ; Test_runtime_config_validity_services.suites
       ])
