; A Keeper's Slack guest inbox and the table kept in step with it: the
; transition matrix over every (state, row) pair, one shared inbox per file,
; one received row per event, one message at a time per conversation, a
; message that acted never runs again, writes only from the claim that holds
; the message, released messages that wait for a newer message or a new run,
; what a server start closes and the run ids it refuses, joined threads, and
; a table built from the whole file, on real files in a temporary directory.
; No network.

(test
 (name test_keeper_slack_guest_inbox)
 (modules test_keeper_slack_guest_inbox)
 (libraries masc_test_deps))
