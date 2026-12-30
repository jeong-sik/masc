(test
 (name test_runtime_models_http)
 (modules test_runtime_models_http world_observer_http_cases skill_marketplace_http_cases)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries exact_output_fixture masc_test_deps masc.skill_config masc.skill_snapshot_service))
