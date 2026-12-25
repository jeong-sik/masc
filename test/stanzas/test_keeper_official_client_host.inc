(test
 (name test_keeper_official_client_host)
 (modules test_keeper_official_client_host)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries alcotest closed_turns_fixture masc masc.patchbay masc_test_deps tool_cable_fixture))
