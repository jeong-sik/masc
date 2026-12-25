(test
 (name test_keeper_goal_verdict_lifecycle)
 (modules test_keeper_goal_verdict_lifecycle)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps exact_output_fixture masc.runtime masc.patchbay masc.patchbay_stage eio_main))
