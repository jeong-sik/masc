let () =
  Alcotest.run "runtime_acp_client"
    (List.concat
       [ Test_runtime_acp_client_profiles.suites
       ; Test_runtime_acp_client_permissions.suites
       ; Test_runtime_acp_client_sessions.suites
       ; Test_runtime_acp_client_refusals.suites
       ; Test_runtime_acp_client_pool.suites
       ; Test_runtime_acp_client_protocol.suites
       ; Test_runtime_acp_client_protocol_layers.suites
       ])
