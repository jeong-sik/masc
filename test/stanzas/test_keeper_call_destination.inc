; What a judge is told of the place a call leaves its words in: from Slack's answer
; to the text that explains it, which is read from config/prompts. No network.

(test
 (name test_keeper_call_destination)
 (modules test_keeper_call_destination)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc masc.slack_audience_laws masc_test_deps))
