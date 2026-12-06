(test
 (name test_official_client_claim_cause)
 (modules test_official_client_claim_cause)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries alcotest masc masc_test_deps unix))
