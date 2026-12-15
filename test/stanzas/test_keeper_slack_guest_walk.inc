; One Slack guest walk on a fake Claude Code CLI: the answer, the host
; Keeper's files left as they were, and the walk base and its config folders
; removed on every way out of the walk, with the start-up sweep of what a
; stopped walk left. Real files in temporary directories. No network.

(test
 (name test_keeper_slack_guest_walk)
 (modules test_keeper_slack_guest_walk)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc masc_test_deps))
