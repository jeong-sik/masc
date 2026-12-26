let () =
  Alcotest.run
    "keeper official-client host"
    (List.concat
       [ Test_keeper_official_client_host_resume.suites
       ; Test_keeper_official_client_host_carrier.suites
       ; Test_keeper_official_client_host_profile.suites
       ; Test_keeper_official_client_host_tools.suites
       ; Test_keeper_official_client_host_results.suites
       ; Test_keeper_official_client_host_encoding.suites
       ; Test_keeper_official_client_host_seed.suites
       ])
