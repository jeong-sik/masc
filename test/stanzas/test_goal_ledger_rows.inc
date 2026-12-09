; Goal ledger rows (stages RFC section 7.3): each phase row names its phases,
; criterion revision, actor kind and cause, and a published criterion review
; adds a goal_criterion_reviewed row.

(test
 (name test_goal_ledger_rows)
 (modules test_goal_ledger_rows)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps))
