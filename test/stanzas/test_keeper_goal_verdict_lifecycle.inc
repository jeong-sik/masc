(test
 (name test_keeper_goal_verdict_lifecycle)
 (modules test_keeper_goal_verdict_lifecycle)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps exact_output_fixture masc.runtime eio_main))
