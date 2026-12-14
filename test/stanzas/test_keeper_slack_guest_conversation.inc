; A Slack guest's conversation as the next guest walk reads it: which
; conversation a key names, what an append leaves, the count and byte bounds
; on the newest exchanges, a bad row that stops the read, and a torn row, on
; real files in a temporary directory. No network.

(test
 (name test_keeper_slack_guest_conversation)
 (modules test_keeper_slack_guest_conversation)
 (libraries masc_test_deps))
