; Goal ledger rows (stages RFC sections 7.3 and 7.11): each phase row names
; its phases, criterion revision, actor kind and cause, a published criterion
; review adds a goal_criterion_reviewed row, and a recorded measurement adds
; a measured row.

(test
 (name test_goal_ledger_rows)
 (modules test_goal_ledger_rows)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries goal_measure_fixture masc.goal_measure masc.patchbay_causes masc_test_deps))
