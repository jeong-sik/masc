; The runner that answers a Keeper's Slack guests from its guest inbox: the
; rows each way through one message writes, what the guest is told and
; where, the exchange the conversation keeps, the exit row on an exception
; and on a cancellation (slack_guest_message_cases); one message at a time
; per conversation, walks of several conversations up to the slots, a drain
; that outlives a message that raised, and what a start of a new run
; closes, tells and runs again, once per run. The judgment, the host, the
; walk and Slack are fakes (slack_guest_runner_rig); the inbox and the
; conversation are real files in a temporary directory. No network.

(test
 (name test_server_slack_guest_runner)
 (modules
  test_server_slack_guest_runner
  slack_guest_runner_rig
  slack_guest_message_cases)
 (libraries masc masc_test_deps))
