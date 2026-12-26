(test
 (name test_keeper_official_client_host)
 (modules
   test_keeper_official_client_host
   test_keeper_official_client_host_carrier
   test_keeper_official_client_host_encoding
   test_keeper_official_client_host_fixture
   test_keeper_official_client_host_profile
   test_keeper_official_client_host_results
   test_keeper_official_client_host_resume
   test_keeper_official_client_host_seed
   test_keeper_official_client_host_tools)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries alcotest closed_turns_fixture masc masc.patchbay masc_test_deps tool_cable_fixture))
